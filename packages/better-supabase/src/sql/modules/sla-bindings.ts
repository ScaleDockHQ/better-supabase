import type { BlockSqlContext } from "../context.ts";
import type { RegisteredSubject } from "../subject-registry.ts";

import { isRecord } from "../../core/guards.ts";
import { subjectTypeIdent } from "../../core/subject-type.ts";
import { sqlIdent, sqlString } from "../../core/template.ts";
import { registeredSubjects } from "../subject-registry.ts";
import { onSettings } from "../subjects.ts";

const TIME = /^([01]\d|2[0-3]):[0-5]\d$/;
const COLUMN = /^[a-z_][a-z0-9_]{0,62}$/;

export interface BusinessHours {
  readonly timeZone: string;
  readonly start: string;
  readonly end: string;
  readonly days: readonly number[];
}

export function businessHours(ctx: BlockSqlContext): BusinessHours {
  const raw = ctx.option("businessHours") ?? {};
  const where = "blocks.sla.options.businessHours";

  if (!isRecord(raw)) {
    throw new TypeError(`${where} must be an object`);
  }

  const timeZone = raw["timeZone"] ?? "UTC";
  const start = raw["start"] ?? "09:00";
  const end = raw["end"] ?? "17:00";
  const days = raw["days"] ?? [1, 2, 3, 4, 5];

  if (
    typeof timeZone !== "string" ||
    !/^[A-Za-z_]+(\/[A-Za-z_+-]+)*$/.test(timeZone)
  ) {
    throw new TypeError(
      `${where}.timeZone must be an IANA name such as Europe/Amsterdam`,
    );
  }

  if (
    typeof start !== "string" ||
    typeof end !== "string" ||
    !TIME.test(start) ||
    !TIME.test(end) ||
    end <= start
  ) {
    throw new TypeError(
      `${where}.start and end are HH:MM with end after start`,
    );
  }

  if (
    !Array.isArray(days) ||
    days.length === 0 ||
    days.some(
      (day) =>
        typeof day !== "number" || !Number.isInteger(day) || day < 1 || day > 7,
    )
  ) {
    throw new TypeError(
      `${where}.days lists ISO weekdays, 1 Monday to 7 Sunday`,
    );
  }

  return { timeZone, start, end, days: days.map(Number) };
}

/** A record type whose status column drives its clocks. */
export interface SlaBinding {
  readonly subject: RegisteredSubject;
  readonly status: string;
  readonly priority?: string;
  /**
   * The column holding the record's owner, notified and reassigned by the
   * ladder.
   */
  readonly owner?: string;
  /** Statuses that pause the clocks, such as waiting on the customer. */
  readonly pause: readonly string[];
  /** Statuses that resolve the record. */
  readonly resolve: readonly string[];
}

export function bindings(ctx: BlockSqlContext): readonly SlaBinding[] {
  const registry = registeredSubjects(ctx.subjects, ctx.naming);

  return Object.entries(onSettings(ctx)).map(([type, entry]) => {
    const where = `blocks.${ctx.instance}.on.${type}`;
    const subject = registry.find((item) => item.type === type);

    if (subject?.tenant === undefined) {
      throw new TypeError(
        `${where}: register "${type}" with a tenant column in config.recordTypes first`,
      );
    }

    if (!isRecord(entry)) {
      throw new TypeError(`${where} must be an object`);
    }

    const status = entry["status"];
    const priority = entry["priority"];

    if (typeof status !== "string" || !COLUMN.test(status)) {
      throw new TypeError(`${where}.status must be a column name`);
    }

    if (
      priority !== undefined &&
      (typeof priority !== "string" || !COLUMN.test(priority))
    ) {
      throw new TypeError(`${where}.priority must be a column name`);
    }

    const owner = entry["owner"];

    if (
      owner !== undefined &&
      (typeof owner !== "string" || !COLUMN.test(owner))
    ) {
      throw new TypeError(`${where}.owner must be a column name`);
    }

    const list = (key: string): readonly string[] => {
      const value = entry[key] ?? [];

      if (
        !Array.isArray(value) ||
        value.some((item) => typeof item !== "string")
      ) {
        throw new TypeError(`${where}.${key} must be a list of statuses`);
      }

      return value.map(String);
    };

    return {
      subject,
      status,
      pause: list("pause"),
      resolve: list("resolve"),
      ...(typeof priority === "string" && { priority }),
      ...(typeof owner === "string" && { owner }),
    };
  });
}

const textArray = (items: readonly string[]): string =>
  `${sqlString(`{${items.map((item) => `"${item.replaceAll('"', '\\"')}"`).join(",")}}`)}::text[]`;

export function bindingTrigger(
  binding: SlaBinding,
  fn: (name: string) => string,
): string {
  const type = binding.subject.type;
  const name = `bsb_sla_${subjectTypeIdent(type)}`;
  const status = sqlIdent(binding.status);

  const priority =
    binding.priority === undefined
      ? "null"
      : `new.${sqlIdent(binding.priority)}::text`;

  const id = `new.${binding.subject.id}::text`;

  const watched = [
    binding.status,
    ...(binding.priority === undefined ? [] : [binding.priority]),
  ]
    .map(sqlIdent)
    .join(", ");

  return `
create or replace function better_supabase.${name}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    perform ${fn("start_sla_clocks")}(${sqlString(type)}, ${id}, ${priority}, true);
    return null;
  end if;
  ${
    binding.priority === undefined
      ? ""
      : `if new.${sqlIdent(binding.priority)} is distinct from old.${sqlIdent(binding.priority)} then
    perform ${fn("start_sla_clocks")}(${sqlString(type)}, ${id}, ${priority}, true);
  end if;`
  }
  if new.${status} is distinct from old.${status} then
    if new.${status}::text = any (${textArray(binding.resolve)}) then
      perform ${fn("record_sla_event")}(${sqlString(type)}, ${id}, 'resolved');
    elsif old.${status}::text = any (${textArray(binding.resolve)}) then
      perform ${fn("record_sla_event")}(${sqlString(type)}, ${id}, 'reopened');
    end if;
    if new.${status}::text = any (${textArray(binding.pause)}) then
      perform ${fn("record_sla_event")}(${sqlString(type)}, ${id}, 'paused');
    elsif old.${status}::text = any (${textArray(binding.pause)}) then
      perform ${fn("record_sla_event")}(${sqlString(type)}, ${id}, 'resumed');
    end if;
  end if;
  return null;
end;
$$;
drop trigger if exists ${name} on ${binding.subject.qualified};
create trigger ${name} after insert or update of ${watched} on ${binding.subject.qualified}
for each row execute function better_supabase.${name}();`;
}

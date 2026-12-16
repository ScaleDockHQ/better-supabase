/**
 * Pipelines, stages, deals and activities from Pipedrive, mapped to the import
 * targets `pipeline`, `pipeline_stage`, `deal` and `activity`.
 *
 * Every field name these targets read is in this one module, so it can follow
 * the targets' `write` functions in one place. The names follow the logical
 * column names of the `pipelines`, `deals` and `activities` blocks
 * (`DEAL_COLUMNS`, the `pipeline_stages` and `activities` table specs), the way
 * the contacts targets read `displayName` or `postalCode`. Refs name the import
 * key of the record they point at; the target declares which entity each ref
 * field resolves in:
 *
 * | Target           | Refs                                                                            |
 * | ---------------- | ------------------------------------------------------------------------------- |
 * | `pipeline_stage` | `pipeline` (pipeline)                                                           |
 * | `deal`           | `pipeline` (pipeline), `stage` (pipeline_stage), `company` and `person` (party) |
 * | `activity`       | `deal` (deal), `company` and `person` (party)                                   |
 */
import type { SourceItem } from "better-supabase/blocks/imports";

import type { Json } from "./client.ts";

import { num, obj, str } from "./client.ts";
import { idOf, organizationKey, personKey, timeOf } from "./contacts.ts";

/** The subject type a Pipedrive pipeline orders. */
const DEAL_SUBJECT = "deal";

const stamp = (row: Json): { readonly sourceUpdatedAt?: string } => {
  const at = timeOf(row["update_time"]);

  return at === undefined ? {} : { sourceUpdatedAt: at };
};

/** `true` for a row Pipedrive marks deleted; v2 sends `is_deleted`. */
const deleted = (row: Json): boolean =>
  row["is_deleted"] === true || row["active_flag"] === false;

/** The day part of a date or time, `YYYY-MM-DD`. */
const dayOf = (value: unknown): string | undefined => {
  const text = str(value);

  return text !== undefined && /^\d{4}-\d{2}-\d{2}/u.test(text)
    ? text.slice(0, 10)
    : undefined;
};

/**
 * A pipeline. `key` is a stable code for the pipeline in the app (the
 * `pipelines.key` column); `position` is Pipedrive's `order_nr`, which the
 * target turns into its own rank.
 */
export function mapPipeline(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const name = str(row["name"]);

  if (id === undefined || name === undefined) {
    return undefined;
  }

  const position = num(row["order_nr"]);

  return {
    key: id,
    data: {
      subjectType: DEAL_SUBJECT,
      key: `pipedrive-${id}`,
      name,
      ...(position === undefined ? {} : { position }),
      ...(deleted(row)
        ? { archivedAt: timeOf(row["update_time"]) ?? null }
        : {}),
    },
    ...stamp(row),
  };
}

/**
 * A stage. Pipedrive stages are all open: a deal is won or lost by its
 * `status`, not by moving to a stage, so every stage maps to category `open`.
 * `rottingAfterDays` is set only when rotting is on.
 */
export function mapStage(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const name = str(row["name"]);
  const pipeline = idOf(row["pipeline_id"]);

  if (id === undefined || name === undefined || pipeline === undefined) {
    return undefined;
  }

  const position = num(row["order_nr"]);
  const probability = num(row["deal_probability"]);
  const rotting = num(row["days_to_rotten"]);

  return {
    key: id,
    data: {
      key: `pipedrive-${id}`,
      name,
      category: "open",
      ...(position === undefined ? {} : { position }),
      ...(probability === undefined ? {} : { probability }),
      ...(row["is_deal_rot_enabled"] === true && rotting !== undefined
        ? { rottingAfterDays: rotting }
        : {}),
      ...(deleted(row)
        ? { archivedAt: timeOf(row["update_time"]) ?? null }
        : {}),
    },
    refs: { pipeline },
    ...stamp(row),
  };
}

/**
 * The minor units of a currency, such as 2 for `EUR` and 0 for `JPY`, from
 * `Intl`. An unknown code counts as 2.
 */
function minorDigits(currency: string): number {
  try {
    return (
      new Intl.NumberFormat("en", {
        style: "currency",
        currency,
      }).resolvedOptions().maximumFractionDigits ?? 2
    );
  } catch {
    return 2;
  }
}

/** A major-unit amount as minor units, as text: `1234.5` EUR is `"123450"`. */
export function minorUnits(value: number, currency: string): string {
  return String(Math.round(value * 10 ** minorDigits(currency)));
}

const OUTCOMES: Readonly<Record<string, string>> = {
  open: "open",
  won: "won",
  lost: "lost",
};

/**
 * A deal. `amount` is in minor units as text (the `deals.amount` column is a
 * bigint of minor units) and `outcome` is `open`, `won` or `lost`. Pipedrive
 * user ids do not match app users, so the owner travels as `externalOwnerId`
 * for the target to map or drop.
 */
export function mapDeal(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const name = str(row["title"]);

  if (id === undefined || name === undefined || deleted(row)) {
    return undefined;
  }

  const currency = str(row["currency"])?.toUpperCase();
  const value = num(row["value"]);
  const outcome = OUTCOMES[str(row["status"]) ?? "open"];
  const probability = num(row["probability"]);
  const closeOn = dayOf(row["expected_close_date"]);
  const openedOn = dayOf(row["add_time"]);

  const closedAt =
    outcome === "won"
      ? timeOf(row["won_time"] ?? row["close_time"])
      : outcome === "lost"
        ? timeOf(row["lost_time"] ?? row["close_time"])
        : undefined;

  const lostReason = outcome === "lost" ? str(row["lost_reason"]) : undefined;
  const owner = idOf(row["owner_id"] ?? row["user_id"]);
  const pipeline = idOf(row["pipeline_id"]);
  const stage = idOf(row["stage_id"]);
  const person = idOf(row["person_id"]);
  const org = idOf(row["org_id"]);

  return {
    key: id,
    data: {
      name,
      outcome: outcome ?? "open",
      source: "pipedrive",
      ...(currency === undefined ? {} : { currency }),
      ...(value === undefined || currency === undefined
        ? {}
        : { amount: minorUnits(value, currency) }),
      ...(probability === undefined ? {} : { probability }),
      ...(closeOn === undefined ? {} : { closeOn }),
      ...(openedOn === undefined ? {} : { openedOn }),
      ...(closedAt === undefined ? {} : { closedAt }),
      ...(lostReason === undefined ? {} : { lostReason }),
      ...(owner === undefined ? {} : { externalOwnerId: owner }),
    },
    refs: {
      ...(pipeline === undefined ? {} : { pipeline }),
      ...(stage === undefined ? {} : { stage }),
      ...(org === undefined ? {} : { company: organizationKey(org) }),
      ...(person === undefined ? {} : { person: personKey(person) }),
    },
    ...stamp(row),
  };
}

/**
 * Pipedrive activity types to the activities block's default types (`call`,
 * `email`, `meeting`, `note`, `task`). A custom type maps to `task` and keeps
 * its Pipedrive key in `externalType`.
 */
const ACTIVITY_TYPES: Readonly<Record<string, string>> = {
  call: "call",
  email: "email",
  meeting: "meeting",
  lunch: "meeting",
  task: "task",
  deadline: "task",
};

/** `HH:MM` or `HH:MM:SS` as seconds. */
const secondsOf = (value: unknown): number | undefined => {
  const match = /^(\d{1,2}):(\d{2})(?::(\d{2}))?$/u.exec(str(value) ?? "");

  if (match === null) {
    return undefined;
  }

  const [, hours = "0", minutes = "0", seconds = "0"] = match;

  return Number(hours) * 3600 + Number(minutes) * 60 + Number(seconds);
};

/**
 * An activity. `dueAt` joins `due_date` and `due_time` (UTC in Pipedrive); an
 * activity without a time is due at the start of its day. `doneAt` is set for a
 * done activity. Persons beyond the first participant travel as
 * `participantKeys`, party import keys, because a ref holds one key.
 */
export function mapActivity(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const title = str(row["subject"]);

  if (id === undefined || title === undefined || deleted(row)) {
    return undefined;
  }

  const rawType = str(row["type"]) ?? "task";
  const type = ACTIVITY_TYPES[rawType] ?? "task";
  const day = dayOf(row["due_date"]);
  const time = str(row["due_time"]);
  const duration = secondsOf(row["duration"]);
  const body = str(row["note"]) ?? str(row["public_description"]);
  const done = row["done"] === true || row["done"] === 1;
  const doneAt = done ? timeOf(row["marked_as_done_time"]) : undefined;
  const owner = idOf(row["owner_id"] ?? row["user_id"]);
  const deal = idOf(row["deal_id"]);
  const org = idOf(row["org_id"]);

  const participants: readonly unknown[] = Array.isArray(row["participants"])
    ? row["participants"]
    : [];

  const people = participants.flatMap((entry) => {
    const person = idOf(obj(entry)["person_id"]);

    return person === undefined ? [] : [personKey(person)];
  });

  const own = idOf(row["person_id"]);
  const person = own === undefined ? people[0] : personKey(own);

  const others = people.filter((key) => key !== person);

  const dueAt =
    day === undefined
      ? undefined
      : `${day}T${time !== undefined && /^\d{2}:\d{2}/u.test(time) ? time.slice(0, 5) : "00:00"}:00Z`;

  return {
    key: id,
    data: {
      type,
      title,
      externalRef: `pipedrive:activity:${id}`,
      ...(type === rawType ? {} : { externalType: rawType }),
      ...(body === undefined ? {} : { body }),
      ...(dueAt === undefined ? {} : { dueAt }),
      ...(duration === undefined || duration === 0
        ? {}
        : { durationSeconds: duration }),
      ...(done ? { doneAt: doneAt ?? dueAt ?? null } : {}),
      ...(owner === undefined ? {} : { externalOwnerId: owner }),
      ...(others.length === 0 ? {} : { participantKeys: others }),
    },
    refs: {
      ...(deal === undefined ? {} : { deal }),
      ...(org === undefined ? {} : { company: organizationKey(org) }),
      ...(person === undefined ? {} : { person }),
    },
    ...stamp(row),
  };
}

/** The staged rows that become the CRM targets. */
export interface CrmItems {
  readonly pipeline: readonly SourceItem[];
  readonly pipeline_stage: readonly SourceItem[];
  readonly deal: readonly SourceItem[];
  readonly activity: readonly SourceItem[];
}

const each = (
  rows: readonly Json[],
  map: (row: Json) => SourceItem | undefined,
): readonly SourceItem[] =>
  rows.flatMap((row) => {
    const item = map(row);

    return item === undefined ? [] : [item];
  });

/** Maps every pipeline, stage, deal and activity to its target. */
export function mapCrm(input: {
  readonly pipelines: readonly Json[];
  readonly stages: readonly Json[];
  readonly deals: readonly Json[];
  readonly activities: readonly Json[];
}): CrmItems {
  return {
    pipeline: each(input.pipelines, mapPipeline),
    pipeline_stage: each(input.stages, mapStage),
    deal: each(input.deals, mapDeal),
    activity: each(input.activities, mapActivity),
  };
}

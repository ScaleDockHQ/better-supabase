/**
 * Pipelines, stages, deals and activities from Pipedrive, mapped to the import
 * targets `pipeline`, `pipeline_stage`, `deal` and `activity` that the
 * pipelines, deals and activities blocks contribute.
 *
 * Every field name these targets read is in this one module. The targets'
 * `write` functions (`import_pipeline`, `import_pipeline_stage`, `import_deal`,
 * `import_activity`) read:
 *
 * | Target           | Data this module sends                                                                                                         | Refs                                     |
 * | ---------------- | ------------------------------------------------------------------------------------------------------------------------------ | ---------------------------------------- |
 * | `pipeline`       | `name`, `archived`                                                                                                             | none                                     |
 * | `pipeline_stage` | `name`, `probability`, `rottingAfterDays`, `archived`                                                                          | `pipeline`                               |
 * | `deal`           | `name`, `status`, `source`, `currency`, `amount`, `probability`, `closeOn`, `openedOn`, `closedAt`, `lostReason`, `ownerEmail` | `pipeline`, `stage`, `company`, `person` |
 * | `activity`       | `type`, `title`, `body`, `dueAt`, `done`, `doneAt`, `durationSeconds`, `createdAt`, `ownerEmail`                               | `deal`, `person`, `company`              |
 *
 * Refs name the import key of the record they point at; persons and
 * organizations are `party` keys (`person:<id>`, `organization:<id>`).
 */
import type { SourceItem } from "better-supabase/blocks/imports";

import type { Json } from "./client.ts";

import { num, obj, str } from "./client.ts";
import { idOf, organizationKey, personKey, timeOf } from "./contacts.ts";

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
 * The owner's email, when Pipedrive sends the owner as an object (v1 sends
 * `user_id` as `{ id, name, email }`). v2 sends only the user id, which does
 * not match an app user, so the owner is left out and the target keeps its
 * default.
 */
const ownerOf = (row: Json): { readonly ownerEmail?: string } => {
  const email =
    str(obj(row["owner_id"])["email"]) ?? str(obj(row["user_id"])["email"]);

  return email === undefined ? {} : { ownerEmail: email };
};

/**
 * A pipeline. The target derives its `key` from the name and its subject type
 * from the deals block, so neither is sent; a pipeline with the same name is
 * adopted on the first import. A deleted pipeline is archived.
 */
export function mapPipeline(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const name = str(row["name"]);

  if (id === undefined || name === undefined) {
    return undefined;
  }

  return {
    key: id,
    data: { name, ...(deleted(row) ? { archived: true } : {}) },
    ...stamp(row),
  };
}

/**
 * A stage. No category is sent, so the target puts the stage in its pipeline
 * type's first open category: a Pipedrive deal is won or lost by its status,
 * not by its stage. `rottingAfterDays` is set only when rotting is on.
 */
export function mapStage(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const name = str(row["name"]);
  const pipeline = idOf(row["pipeline_id"]);

  if (id === undefined || name === undefined || pipeline === undefined) {
    return undefined;
  }

  const probability = num(row["deal_probability"]);
  const rotting = num(row["days_to_rotten"]);

  return {
    key: id,
    data: {
      name,
      ...(probability === undefined ? {} : { probability }),
      ...(row["is_deal_rot_enabled"] === true && rotting !== undefined
        ? { rottingAfterDays: rotting }
        : {}),
      ...(deleted(row) ? { archived: true } : {}),
    },
    refs: { pipeline },
    ...stamp(row),
  };
}

/**
 * Stages in Pipedrive's order. The stage target appends a new open stage after
 * the pipeline's other open stages, so the import order is the board order.
 */
export function stageOrder(stages: readonly Json[]): readonly Json[] {
  const order = (row: Json): number => num(row["order_nr"]) ?? 0;

  return stages.toSorted(
    (a, b) =>
      (idOf(a["pipeline_id"]) ?? "").localeCompare(
        idOf(b["pipeline_id"]) ?? "",
      ) || order(a) - order(b),
  );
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

/**
 * A major-unit amount as minor units, as integer text (the target casts it to
 * bigint): `1234.5` EUR is `"123450"`.
 */
export function minorUnits(value: number, currency: string): string {
  return String(Math.round(value * 10 ** minorDigits(currency)));
}

const STATUSES: ReadonlySet<string> = new Set(["open", "won", "lost"]);

/**
 * A deal. `amount` is in minor units and `status` is `open`, `won` or `lost`;
 * the target moves a won or lost deal to its pipeline's won or lost stage.
 */
export function mapDeal(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const name = str(row["title"]);

  if (id === undefined || name === undefined || deleted(row)) {
    return undefined;
  }

  const currency = str(row["currency"])?.toUpperCase();
  const value = num(row["value"]);
  const raw = str(row["status"]) ?? "open";
  const status = STATUSES.has(raw) ? raw : "open";
  const probability = num(row["probability"]);
  const closeOn = dayOf(row["expected_close_date"]);
  const openedOn = dayOf(row["add_time"]);

  const closedAt =
    status === "won"
      ? timeOf(row["won_time"] ?? row["close_time"])
      : status === "lost"
        ? timeOf(row["lost_time"] ?? row["close_time"])
        : undefined;

  const lostReason = status === "lost" ? str(row["lost_reason"]) : undefined;
  const pipeline = idOf(row["pipeline_id"]);
  const stage = idOf(row["stage_id"]);
  const person = idOf(row["person_id"]);
  const org = idOf(row["org_id"]);

  return {
    key: id,
    data: {
      name,
      status,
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
      ...ownerOf(row),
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
 * `email`, `meeting`, `note`, `task`); `log_activity` refuses any other type
 * unless the app lists it in `blocks.activities.options.types`. A custom
 * Pipedrive type maps to `task`.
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
 * activity without a time is due at the start of its day. A done activity sends
 * `done: true` and `doneAt` when Pipedrive has the time. The person is the
 * activity's own person, else its first participant; other participants are
 * left out, because the target's `subjects` takes record ids, not import keys.
 */
export function mapActivity(row: Json): SourceItem | undefined {
  const id = idOf(row["id"]);
  const title = str(row["subject"]);

  if (id === undefined || deleted(row)) {
    return undefined;
  }

  const type = ACTIVITY_TYPES[str(row["type"]) ?? "task"] ?? "task";
  const day = dayOf(row["due_date"]);
  const time = str(row["due_time"]);
  const duration = secondsOf(row["duration"]);
  const body = str(row["note"]) ?? str(row["public_description"]);
  const done = row["done"] === true || row["done"] === 1;
  const doneAt = done ? timeOf(row["marked_as_done_time"]) : undefined;
  const createdAt = timeOf(row["add_time"]);
  const deal = idOf(row["deal_id"]);
  const org = idOf(row["org_id"]);

  const participants: readonly unknown[] = Array.isArray(row["participants"])
    ? row["participants"]
    : [];

  const person =
    idOf(row["person_id"]) ??
    participants
      .map((entry) => idOf(obj(entry)["person_id"]))
      .find((value) => value !== undefined);

  const dueAt =
    day === undefined
      ? undefined
      : `${day}T${time !== undefined && /^\d{2}:\d{2}/u.test(time) ? time.slice(0, 5) : "00:00"}:00Z`;

  return {
    key: id,
    data: {
      type,
      ...(title === undefined ? {} : { title }),
      ...(body === undefined ? {} : { body }),
      ...(dueAt === undefined ? {} : { dueAt }),
      ...(done ? { done: true } : {}),
      ...(doneAt === undefined ? {} : { doneAt }),
      ...(duration === undefined || duration === 0
        ? {}
        : { durationSeconds: duration }),
      ...(createdAt === undefined ? {} : { createdAt }),
      ...ownerOf(row),
    },
    refs: {
      ...(deal === undefined ? {} : { deal }),
      ...(person === undefined ? {} : { person: personKey(person) }),
      ...(org === undefined ? {} : { company: organizationKey(org) }),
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
    pipeline_stage: each(stageOrder(input.stages), mapStage),
    deal: each(input.deals, mapDeal),
    activity: each(input.activities, mapActivity),
  };
}

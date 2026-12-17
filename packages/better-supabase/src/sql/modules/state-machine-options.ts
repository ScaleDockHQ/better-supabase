import type { SubjectsConfig } from "../../config/types/subjects.ts";
import type { EntityNames } from "../../core/entity-naming.ts";
import type { BlockSqlContext } from "../context.ts";

import { isRecord } from "../../core/guards.ts";
import { tenantColumnOf } from "../subject-registry.ts";
import { templateRowsOf } from "../template-rows-sql.ts";
import { workflowOf } from "./state-machine-lifecycle.ts";

const NAME = /^[a-z][a-z0-9_]*$/;
const FUNCTION = /^([a-z_][a-z0-9_]*\.)?[a-z_][a-z0-9_]*$/;
const SETTING = /^[a-z][a-z0-9_]*\.[a-z][a-z0-9_.]*$/;
const ID_TYPE = /^[a-z][a-z0-9_ ]{0,62}$/;

export interface Machine {
  readonly name: string;
  readonly table: string;
  readonly column: string;
  readonly idColumn: string;
  /** The id column's type, so lookups compare on the primary key's own type. */
  readonly idType?: string;
  readonly tenantColumn: string;
  readonly initial: string;
  readonly transitions: Readonly<Record<string, readonly string[]>>;
  /** Transitions only an approved request of the approvals module may make. */
  readonly requiresApproval: Readonly<Record<string, readonly string[]>>;
  /** The column the trigger sets to `now()` when a record enters a status. */
  readonly stamps: Readonly<Record<string, string>>;
  /** The checks a transition must pass, besides the edge itself. */
  readonly guards: readonly Guard[];
  /** Writes a timeline row (label snapshot, display order, cleared_at). */
  readonly stages: boolean;
  /** Keeps a `subject_lifecycles` row: pause, flags and the pinned version. */
  readonly lifecycle: boolean;
  /** The machine version a new record is pinned to. */
  readonly version: number;
  /** The statuses in display order, for `step` and `progress`. */
  readonly order: readonly string[];
  /** The flags `set_lifecycle_flag` accepts. */
  readonly flags: readonly string[];
  /**
   * The workflow-editor definition slug whose published version is the machine:
   * its stages, transitions and initial status come from the graph.
   */
  readonly workflow?: string;
  /**
   * Where the history lives: unset for the block's `status_history`, `"app"`
   * when the app writes and reads its own history, or an app table the block
   * reads (and writes, unless `write` is false).
   */
  readonly history?: "app" | AppHistory;
  /**
   * Set by a block's state-machine contribution: the status may stay null, and
   * a null status may only move to `initial`.
   */
  readonly optional?: true;
  /** The column that marks a template row; the transition trigger skips it. */
  readonly template?: string;
  /**
   * Statuses a client may insert a record in besides the initial one and its
   * one-step targets; `*` lets a client insert any status.
   */
  readonly insertStatuses?: readonly string[];
  /**
   * Makes the status column writable only while a transaction setting holds a
   * value: `lock: { setting: "app.order_transition" }` refuses every status
   * change (the block's `transition()` included) with `STATE_LOCKED` unless the
   * app's function ran `set_config('app.order_transition', 'on', true)` first.
   * An import run is exempt, as it is from the edges.
   */
  readonly lock?: MachineLock;
  /**
   * Deletes the machine's history, stages and lifecycle rows when its subject
   * row is deleted.
   */
  readonly cascade?: true;
  /**
   * The machine comes from another block. Its trigger is attached after that
   * block creates the table, because this module is installed first.
   */
  readonly contributed?: true;
  /** The name of each move, by `from>to`, for the event's `transition`. */
  readonly moves?: Readonly<Record<string, string>>;
  /** Named domain actions on this machine (`options.machines.<name>.actions`). */
  readonly actions?: readonly MachineAction[];
}

/** One named action on a machine (`options.machines.<name>.actions.<name>`). */
export interface MachineAction {
  readonly name: string;
  readonly from: readonly string[];
  readonly to: string | { readonly oneOf: readonly string[] };
  readonly permission?: string;
  readonly check?: string;
  readonly requiresApproval?: boolean;
  readonly risk?: "low" | "medium" | "high";
  readonly run?: string;
}

/**
 * `options.machines.<name>.guards.<from>.<to>`: a permission key the caller
 * must hold in the record's tenant, a function of the record's row that must
 * return true, or both.
 */
export interface Guard {
  readonly from: string;
  readonly to: string;
  readonly permission?: string;
  readonly check?: string;
}

/** The transaction setting that unlocks a machine's status column. */
export interface MachineLock {
  readonly setting: string;
  readonly value: string;
}

/** An app table that keeps a machine's history. */
export interface AppHistory {
  readonly table: string;
  /** False when the app writes the rows itself; the block only reads them. */
  readonly write: boolean;
  readonly id: string;
  readonly from: string;
  readonly to: string;
  readonly actor: string;
  readonly reason: string;
  readonly subject: string;
  readonly tenant: string;
  readonly createdAt: string;
  /** Optional columns for the actor fields `transition()` passes. */
  readonly actorName?: string;
  readonly actorEmail?: string;
  readonly ip?: string;
  readonly userAgent?: string;
}

/** The actor fields beyond the user id, by app history key. */
export const ACTOR_FIELDS = [
  ["actorName", "name"],
  ["actorEmail", "email"],
  ["ip", "ip"],
  ["userAgent", "userAgent"],
] as const;

/** The column an actor field takes in an app history table, by name. */
const ACTOR_COLUMNS = {
  actorName: "actor_name",
  actorEmail: "actor_email",
  ip: "ip",
  userAgent: "user_agent",
} as const;

export function machines(ctx: BlockSqlContext): readonly Machine[] {
  const raw = ctx.option("machines") ?? {};

  if (typeof raw !== "object" || Array.isArray(raw)) {
    throw new TypeError(
      "blocks.state-machine.options.machines must be an object",
    );
  }

  const configured = Object.entries(raw).map(([name, entry]) =>
    machine(name, entry, ctx.subjects, ctx.naming, ctx.declaredColumns),
  );

  const names = new Set(configured.map((each) => each.name));

  const contributed = ctx
    .contributions("state-machine")
    .filter((each) => each.declared !== true && !names.has(each.name))
    .map((each): Machine => {
      const item = machine(
        each.name,
        each.entry,
        ctx.subjects,
        ctx.naming,
        ctx.declaredColumns,
      );

      const moves = each.moves === undefined ? {} : { moves: each.moves };

      if (each.optional !== true) {
        return { ...item, ...moves, contributed: true };
      }

      if (item.stages || item.lifecycle || item.workflow !== undefined) {
        throw new TypeError(
          `the ${each.name} machine is optional, which stages, lifecycle and workflow don't support`,
        );
      }

      return { ...item, ...moves, optional: true };
    });

  return [...configured, ...contributed];
}

/**
 * The machines other blocks declare and run themselves (`BlockMachine`). This
 * block keeps their history and reads it; an app machine of the same name
 * replaces one.
 */
export function declared(ctx: BlockSqlContext): readonly Machine[] {
  const names = new Set(Object.keys(ctx.option("machines") ?? {}));

  return ctx
    .contributions("state-machine")
    .filter((each) => each.declared === true && !names.has(each.name))
    .map((each): Machine => ({
      ...machine(each.name, each.entry, ctx.subjects, ctx.naming),
      contributed: true,
    }));
}

const qualified = (table: string): string =>
  table.includes(".") ? table : `public.${table}`;

/**
 * The name of the app's own machine on a table's column, with the table it
 * names or its `config.recordTypes` entry has.
 */
export function appMachineName(
  ctx: BlockSqlContext,
  table: string,
  column: string,
): string | undefined {
  const raw = ctx.of("state-machine").option("machines");

  return Object.entries(isRecord(raw) ? raw : {}).find(([name, entry]) => {
    if (!isRecord(entry) || entry["column"] !== column) {
      return false;
    }

    const own = entry["table"] ?? ctx.subjects[name]?.table;

    return typeof own === "string" && qualified(own) === qualified(table);
  })?.[0];
}

/**
 * Who else records the changes of a machine's column under the machine's name:
 * the `trigger` another block put on it, or that block's `functions`. Neither
 * for a machine of the same name on a table of the app.
 */
export function otherRecorder(
  ctx: BlockSqlContext,
  item: Machine,
): "trigger" | "functions" | undefined {
  const table = qualified(item.table);

  const own = ctx
    .contributions("state-machine")
    .find((each) => each.declared === true && each.name === item.name);

  if (own !== undefined) {
    if (own.entry["table"] !== table || own.entry["column"] !== item.column) {
      return undefined;
    }

    return own.inFunctions === true ? "functions" : "trigger";
  }

  return ctx.recordedEvents().get(`${item.name}.status_changed`) === table
    ? "functions"
    : undefined;
}

/**
 * The table keys of `config.recordTypes.<name>`, used when the machine names no
 * table.
 */
function registered(
  name: string,
  registry: SubjectsConfig,
  where: string,
  naming: EntityNames,
): Record<string, unknown> {
  const entry = Object.hasOwn(registry, name) ? registry[name] : undefined;

  if (entry === undefined) {
    return {};
  }

  if (entry.tenant === false) {
    throw new TypeError(
      `${where}: config.recordTypes.${name} has no tenant column, which a machine needs`,
    );
  }

  return {
    table: entry.table,
    ...(entry.id !== undefined && { id: entry.id }),
    ...(entry.idType !== undefined && { idType: entry.idType }),
    tenant: entry.tenant ?? naming.rename("organization_id"),
  };
}

function machine(
  name: string,
  entry: unknown,
  registry: SubjectsConfig,
  naming: EntityNames,
  declared?: Readonly<Record<string, readonly string[]>>,
): Machine {
  const where = `blocks.state-machine.options.machines.${name}`;

  if (!NAME.test(name)) {
    throw new TypeError(`${where} has an invalid name`);
  }

  if (typeof entry !== "object" || entry === null || Array.isArray(entry)) {
    throw new TypeError(`${where} must be an object`);
  }

  const own: Record<string, unknown> = {};

  for (const [key, value] of Object.entries(entry)) {
    own[key] = value;
  }

  const given =
    own["table"] === undefined
      ? { ...registered(name, registry, where, naming), ...own }
      : own;

  const workflow = workflowOf(given, where);

  const record =
    workflow === undefined
      ? given
      : { ...given, initial: "", transitions: {}, lifecycle: true };

  const table = record["table"];
  const column = record["column"];
  const initial = record["initial"];
  const actions = actionsOf(record["actions"], `${where}.actions`);
  const transitions =
    record["transitions"] ?? (actions.length > 0 ? {} : undefined);

  if (typeof table !== "string" || typeof column !== "string") {
    throw new TypeError(`${where} needs table and column`);
  }

  if (!NAME.test(column)) {
    throw new TypeError(`${where}.column must be a column name`);
  }

  if (typeof initial !== "string") {
    throw new TypeError(`${where}.initial must be a status`);
  }

  if (
    typeof transitions !== "object" ||
    transitions === null ||
    Array.isArray(transitions)
  ) {
    throw new TypeError(
      `${where}.transitions must be an object of status to statuses`,
    );
  }

  const edges = edgesOf(transitions, `${where}.transitions`);

  const gated = edgesOf(
    record["requiresApproval"] ?? {},
    `${where}.requiresApproval`,
  );

  // Desugar named actions into transitions, guards, and requiresApproval.
  const actionGuards: Guard[] = [];

  for (const action of actions) {
    const targets = typeof action.to === "string" ? [action.to] : action.to.oneOf;

    for (const from of action.from) {
      edges[from] = [...new Set([...(edges[from] ?? []), ...targets])];

      if (action.requiresApproval === true) {
        gated[from] = [...new Set([...(gated[from] ?? []), ...targets])];
      }

      if (action.permission !== undefined || action.check !== undefined) {
        for (const to of targets) {
          actionGuards.push({
            from,
            to,
            ...(action.permission === undefined
              ? {}
              : { permission: action.permission }),
            ...(action.check === undefined ? {} : { check: action.check }),
          });
        }
      }
    }
  }

  for (const [from, to] of Object.entries(gated)) {
    for (const status of to) {
      if (!edges[from]?.includes(status)) {
        throw new TypeError(
          `${where}.requiresApproval.${from}: ${status} is not an allowed transition`,
        );
      }
    }
  }

  const known = (status: string): boolean =>
    workflow !== undefined ||
    status === initial ||
    Object.hasOwn(edges, status) ||
    Object.values(edges).some((to) => to.includes(status));

  const stamps = stampsOf(record["stamps"], `${where}.stamps`, known);

  const guards = [
    ...guardsOf(
      record["guards"],
      `${where}.guards`,
      (from, to) => workflow !== undefined || edges[from]?.includes(to) === true,
    ),
    ...actionGuards,
  ];

  const idType = record["idType"];

  if (
    idType !== undefined &&
    (typeof idType !== "string" || !ID_TYPE.test(idType))
  ) {
    throw new TypeError(`${where}.idType must be a type name such as uuid`);
  }

  const lifecycle = record["lifecycle"] ?? false;

  if (typeof lifecycle !== "boolean") {
    throw new TypeError(`${where}.lifecycle must be true or false`);
  }

  const version = record["version"] ?? 1;

  if (
    typeof version !== "number" ||
    !Number.isInteger(version) ||
    version < 1
  ) {
    throw new TypeError(`${where}.version must be a positive integer`);
  }

  const flags = namesOf(record["flags"], `${where}.flags`);

  if (!lifecycle && (record["version"] !== undefined || flags.length > 0)) {
    throw new TypeError(`${where}: version and flags need lifecycle: true`);
  }

  const statuses = new Set([
    initial,
    ...Object.keys(edges),
    ...Object.values(edges).flat(),
  ]);

  const order = statusList(record["order"], `${where}.order`);

  for (const status of order) {
    if (!statuses.has(status)) {
      throw new TypeError(`${where}.order: ${status} is not a status`);
    }
  }

  const tenantColumn =
    typeof record["tenant"] === "string"
      ? record["tenant"]
      : tenantColumnOf(table, registry, naming);

  if (tenantColumn === undefined) {
    throw new TypeError(
      `${where}: ${table} has no tenant column in config.recordTypes, which a machine needs`,
    );
  }

  const history = historyOf(record["history"], where, tenantColumn, declared);

  const insertStatuses = statusList(
    record["insertStatuses"],
    `${where}.insertStatuses`,
  );

  for (const status of insertStatuses) {
    if (status !== "*" && !statuses.has(status)) {
      throw new TypeError(`${where}.insertStatuses: ${status} is not a status`);
    }
  }

  const lock = lockOf(record["lock"], `${where}.lock`);
  const cascade = record["cascade"];

  if (cascade !== undefined && typeof cascade !== "boolean") {
    throw new TypeError(`${where}.cascade must be true or false`);
  }

  return {
    name,
    table,
    column,
    idColumn: typeof record["id"] === "string" ? record["id"] : "id",
    ...(idType === undefined ? {} : { idType }),
    tenantColumn,
    initial,
    transitions: edges,
    requiresApproval: gated,
    stamps,
    guards,
    stages: record["stages"] === true,
    lifecycle,
    version,
    order,
    flags,
    ...(workflow === undefined ? {} : { workflow }),
    ...(history === undefined ? {} : { history }),
    ...(insertStatuses.length === 0 ? {} : { insertStatuses }),
    ...(lock === undefined ? {} : { lock }),
    ...(cascade === true ? { cascade: true as const } : {}),
    ...(actions.length === 0 ? {} : { actions }),
    ...templateOf(table, registry),
  };
}

/**
 * `lock`: a setting name (`"app.order_transition"`, which unlocks on `on`) or
 * `{ setting, value? }`. The setting needs a dot, as custom settings do.
 */
function lockOf(value: unknown, where: string): MachineLock | undefined {
  if (value === undefined) {
    return undefined;
  }

  const entry =
    typeof value === "string" ? { setting: value } : objectOf(value, where);

  const setting = entry["setting"];
  const unlocked = entry["value"] ?? "on";

  if (typeof setting !== "string" || !SETTING.test(setting)) {
    throw new TypeError(
      `${where}.setting must be a custom setting name such as app.order_transition`,
    );
  }

  if (typeof unlocked !== "string" || unlocked === "") {
    throw new TypeError(`${where}.value must be a non-empty string`);
  }

  return { setting, value: unlocked };
}

/** The template column of the subject whose table this machine numbers. */
function templateOf(
  table: string,
  registry: SubjectsConfig,
): { readonly template: string } | Record<string, never> {
  const bare = table.includes(".")
    ? table.slice(table.lastIndexOf(".") + 1)
    : table;

  for (const entry of Object.values(registry)) {
    const entryBare = entry.table.includes(".")
      ? entry.table.slice(entry.table.lastIndexOf(".") + 1)
      : entry.table;

    if (entry.table !== table && entryBare !== bare) {
      continue;
    }

    const column = templateRowsOf(entry)?.column;

    if (column !== undefined) {
      return { template: column };
    }
  }

  return {};
}

function actionsOf(
  value: unknown,
  where: string,
): readonly MachineAction[] {
  if (value === undefined) {
    return [];
  }

  return Object.entries(objectOf(value, where)).map(
    ([actionName, raw]): MachineAction => {
      const at = `${where}.${actionName}`;

      if (!NAME.test(actionName)) {
        throw new TypeError(`${at} has an invalid action name`);
      }

      const entry = objectOf(raw, at);
      const fromRaw = entry["from"];
      const from =
        typeof fromRaw === "string"
          ? [fromRaw]
          : Array.isArray(fromRaw) &&
              fromRaw.length > 0 &&
              fromRaw.every((item) => typeof item === "string")
            ? (fromRaw as readonly string[])
            : undefined;

      if (from === undefined) {
        throw new TypeError(`${at}.from must be a status or list of statuses`);
      }

      const toRaw = entry["to"];
      let to: string | { readonly oneOf: readonly string[] };

      if (typeof toRaw === "string" && toRaw !== "") {
        to = toRaw;
      } else if (
        isRecord(toRaw) &&
        Array.isArray(toRaw["oneOf"]) &&
        toRaw["oneOf"].length > 0 &&
        toRaw["oneOf"].every((item) => typeof item === "string")
      ) {
        to = { oneOf: toRaw["oneOf"] as readonly string[] };
      } else {
        throw new TypeError(
          `${at}.to must be a status or { oneOf: [...] }`,
        );
      }

      const permission = entry["permission"];

      if (
        permission !== undefined &&
        (typeof permission !== "string" || permission === "")
      ) {
        throw new TypeError(`${at}.permission must be a permission key`);
      }

      const check = entry["check"];

      if (
        check !== undefined &&
        (typeof check !== "string" || !FUNCTION.test(check))
      ) {
        throw new TypeError(`${at}.check must be a SQL function name`);
      }

      const run = entry["run"];

      if (run !== undefined && (typeof run !== "string" || !FUNCTION.test(run))) {
        throw new TypeError(`${at}.run must be a SQL function name`);
      }

      const requiresApproval = entry["requiresApproval"];

      if (
        requiresApproval !== undefined &&
        typeof requiresApproval !== "boolean"
      ) {
        throw new TypeError(`${at}.requiresApproval must be true or false`);
      }

      const risk = entry["risk"];

      if (
        risk !== undefined &&
        risk !== "low" &&
        risk !== "medium" &&
        risk !== "high"
      ) {
        throw new TypeError(`${at}.risk must be "low", "medium" or "high"`);
      }

      return {
        name: actionName,
        from,
        to,
        ...(permission === undefined ? {} : { permission }),
        ...(check === undefined ? {} : { check }),
        ...(requiresApproval === undefined ? {} : { requiresApproval }),
        ...(risk === undefined ? {} : { risk }),
        ...(run === undefined ? {} : { run }),
      };
    },
  );
}

function edgesOf(
  value: unknown,
  where: string,
): Record<string, readonly string[]> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`${where} must be an object of status to statuses`);
  }

  const edges: Record<string, readonly string[]> = {};

  for (const [from, to] of Object.entries(value)) {
    if (!Array.isArray(to) || to.some((item) => typeof item !== "string")) {
      throw new TypeError(`${where}.${from} must be a list of statuses`);
    }

    edges[from] = to;
  }

  return edges;
}

function objectOf(value: unknown, where: string): Record<string, unknown> {
  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`${where} must be an object`);
  }

  return Object.fromEntries(Object.entries(value));
}

function stampsOf(
  value: unknown,
  where: string,
  known: (status: string) => boolean,
): Record<string, string> {
  const stamps: Record<string, string> = {};

  for (const [status, column] of Object.entries(objectOf(value ?? {}, where))) {
    if (!known(status)) {
      throw new TypeError(`${where}: ${status} is not a status`);
    }

    if (typeof column !== "string" || !NAME.test(column)) {
      throw new TypeError(`${where}.${status} must be a column name`);
    }

    stamps[status] = column;
  }

  return stamps;
}

function guardsOf(
  value: unknown,
  where: string,
  allowed: (from: string, to: string) => boolean,
): Guard[] {
  return Object.entries(objectOf(value ?? {}, where)).flatMap(
    ([from, targets]) =>
      Object.entries(objectOf(targets, `${where}.${from}`)).map(
        ([to, entry]): Guard => {
          const at = `${where}.${from}.${to}`;

          if (!allowed(from, to)) {
            throw new TypeError(
              `${at}: ${from} to ${to} is not an allowed transition`,
            );
          }

          const { permission, check, ...rest } = objectOf(entry, at);

          if (
            Object.keys(rest).length > 0 ||
            (permission === undefined && check === undefined)
          ) {
            throw new TypeError(`${at} takes permission, check or both`);
          }

          if (
            permission !== undefined &&
            (typeof permission !== "string" || permission === "")
          ) {
            throw new TypeError(`${at}.permission must be a permission key`);
          }

          if (
            check !== undefined &&
            (typeof check !== "string" || !FUNCTION.test(check))
          ) {
            throw new TypeError(
              `${at}.check must be a function name such as public.can_send_quote`,
            );
          }

          return {
            from,
            to,
            ...(permission === undefined ? {} : { permission }),
            ...(check === undefined ? {} : { check }),
          };
        },
      ),
  );
}

/** A list of distinct strings, or an empty list when unset. */
function statusList(value: unknown, where: string): readonly string[] {
  if (value === undefined) {
    return [];
  }

  if (
    !Array.isArray(value) ||
    value.some((item) => typeof item !== "string") ||
    new Set(value).size !== value.length
  ) {
    throw new TypeError(`${where} must be a list of distinct statuses`);
  }

  return value.map(String);
}

function namesOf(value: unknown, where: string): readonly string[] {
  const list = statusList(value, where);

  for (const item of list) {
    if (!NAME.test(item)) {
      throw new TypeError(
        `${where}: ${item} must be lowercase letters, digits and underscores`,
      );
    }
  }

  return list;
}

function historyOf(
  value: unknown,
  where: string,
  tenant: string,
  declared?: Readonly<Record<string, readonly string[]>>,
): "app" | AppHistory | undefined {
  if (value === undefined) {
    return undefined;
  }

  if (value === "app") {
    return "app";
  }

  if (typeof value !== "object" || value === null || Array.isArray(value)) {
    throw new TypeError(`${where}.history must be "app" or an object`);
  }

  const record: Record<string, unknown> = {};

  for (const [key, item] of Object.entries(value)) {
    record[key] = item;
  }

  const text = (key: string, fallback: string): string => {
    const item = record[key];

    if (item === undefined) {
      return fallback;
    }

    if (typeof item !== "string" || !NAME.test(item)) {
      throw new TypeError(`${where}.history.${key} must be a column name`);
    }

    return item;
  };

  const table = record["table"];

  if (typeof table !== "string") {
    throw new TypeError(`${where}.history.table is required`);
  }

  const write = record["write"] ?? true;

  if (typeof write !== "boolean") {
    throw new TypeError(`${where}.history.write must be true or false`);
  }

  const extras: Partial<Record<(typeof ACTOR_FIELDS)[number][0], string>> = {};

  // An actor column the history table declares under its conventional name is
  // written without a config entry; one the table lacks stays off.
  const present = declared?.[table.includes(".") ? table : `public.${table}`];

  for (const [key] of ACTOR_FIELDS) {
    if (record[key] !== undefined) {
      extras[key] = text(key, key);
    } else if (present?.includes(ACTOR_COLUMNS[key]) === true) {
      extras[key] = ACTOR_COLUMNS[key];
    }
  }

  return {
    table,
    write,
    ...extras,
    id: text("id", "id"),
    from: text("from", "from_status"),
    to: text("to", "to_status"),
    actor: text("actor", "actor_id"),
    reason: text("reason", "reason"),
    subject: text("subject", "subject_id"),
    tenant: text("tenant", tenant),
    createdAt: text("createdAt", "created_at"),
  };
}

import type { StatusChangedEventData } from "../core/block-events.ts";
import type { BlockSqlContext } from "./context.ts";
import type { StateMachineContribution } from "./contributions.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "./module-types.ts";

import { sqlString } from "../core/template.ts";
import { defaultOperationKey } from "./modules/permissions-model.ts";
import { historyInsert, REASON } from "./modules/state-machine-history.ts";
import { appMachineName } from "./modules/state-machine-options.ts";
import { actorApprovalForbidden, fail, raise, triggerGrant } from "./shared.ts";

/**
 * A named move of a machine (ADR 1434). `from` and `to` name exactly one
 * transition, so the event and the history can say which one happened.
 */
export interface MachineTransition {
  readonly from: readonly string[];
  readonly to: string;
  /** States of `from` the move leaves only with an option, by option name. */
  readonly flagged?: Readonly<Record<string, string>>;
  /**
   * The operation of the block a client role needs to update the column itself.
   * Block functions check their callers on their own. Without one, a client
   * role can't make the move with an update.
   */
  readonly permission?: string;
  /**
   * The approval action that decides the move. While a request of that action
   * is pending for the record, nothing else may make the move.
   */
  readonly approval?: string;
  /**
   * Only a person or the service role may make the move, by any route (ADR
   * 1395): an agent, an OAuth client and a support session get
   * `ACTOR_APPROVAL_FORBIDDEN`.
   */
  readonly humanOnly?: true;
}

/** A status column a block declares as a machine. */
export interface BlockMachine {
  /**
   * The record, which names the event: `invoice` gives
   * `invoice.status_changed`.
   */
  readonly entity: string;
  /** The prefix of the event's subject, such as `invoices`. */
  readonly subject: string;
  /** The logical table. */
  readonly table: string;
  /** The logical column. Defaults to `status`. */
  readonly column?: string;
  /** Every value the column can hold, in the order of the check. */
  readonly states: readonly string[];
  /** States that exist only with an option of the block, by option name. */
  readonly flagged?: Readonly<Record<string, string>>;
  /** The states a new record can start in. */
  readonly initial: readonly string[];
  /** The states nothing leaves. */
  readonly final: readonly string[];
  readonly transitions: Readonly<Record<string, MachineTransition>>;
  /**
   * Who records `<entity>.status_changed`: the machine's trigger by default,
   * `block` when the block's functions record it with fields of their own, or
   * `state-machine` when the block contributes a machine the `state-machine`
   * block runs.
   */
  readonly event?: "block" | "state-machine";
  /** Further event data, by key, from the record's logical columns. */
  readonly data?: Readonly<Record<string, string>>;
  /** The module the table needs, for a table the block creates only with it. */
  readonly needs?: string;
}

/** The spec of an `<entity>.status_changed` event the machine records. */
export const statusEvent = <K extends string = never>(
  subject: string,
  ...data: readonly K[]
): {
  readonly subject: string;
  readonly payload: readonly (K | keyof StatusChangedEventData)[];
} => ({
  subject,
  payload: [
    "organizationId",
    "subjectType",
    "subjectId",
    "id",
    "from",
    "to",
    "transition",
    "reason",
    ...data,
  ],
});

const columnOf = (machine: BlockMachine): string => machine.column ?? "status";

/** The states of the machine on a table's column under the block's options. */
export function machineStates(
  ctx: BlockSqlContext,
  machines: readonly BlockMachine[],
  table: string,
  column = "status",
): readonly string[] {
  return statesOf(ctx, machineOn(machines, table, column));
}

function statesOf(
  ctx: BlockSqlContext,
  machine: BlockMachine,
): readonly string[] {
  return machine.states.filter(flaggedOn(machine.flagged, enabled(ctx)));
}

type OptionOn = (option: string) => boolean;

const enabled =
  (ctx: BlockSqlContext): OptionOn =>
  (option) =>
    ctx.flag(option, false);

/** Whether a state needs no option, or one that is on. */
const flaggedOn =
  (flagged: Readonly<Record<string, string>> | undefined, on: OptionOn) =>
  (state: string): boolean => {
    const option = flagged?.[state];

    return option === undefined || on(option);
  };

interface Edge {
  readonly name: string;
  readonly from: string;
  readonly to: string;
  readonly transition: MachineTransition;
}

/**
 * Every `(from, to)` pair of the machine with the block's options that are on,
 * by default all of them.
 */
export function machineEdges(
  machine: BlockMachine,
  on: OptionOn = () => true,
): readonly Edge[] {
  const exists = flaggedOn(machine.flagged, on);

  return Object.entries(machine.transitions).flatMap(([name, transition]) =>
    transition.from
      .filter(
        (from) =>
          exists(from) &&
          exists(transition.to) &&
          flaggedOn(transition.flagged, on)(from),
      )
      .map((from) => ({ name, from, to: transition.to, transition })),
  );
}

const edgesOf = (
  ctx: BlockSqlContext,
  machine: BlockMachine,
): readonly Edge[] => machineEdges(machine, enabled(ctx));

/** Throws when the declaration contradicts itself. */
export function checkMachine(block: string, machine: BlockMachine): void {
  const where = `${block}.machines.${machine.entity}`;
  const states = new Set(machine.states);

  const known = (state: string, at: string): void => {
    if (!states.has(state)) {
      throw new TypeError(`${where}.${at}: "${state}" is not a state`);
    }
  };

  for (const state of machine.initial) {
    known(state, "initial");
  }

  const seen = new Map<string, string>();

  for (const edge of Object.entries(machine.transitions).flatMap(
    ([name, transition]) =>
      transition.from.map((from) => ({ name, from, to: transition.to })),
  )) {
    known(edge.from, `transitions.${edge.name}.from`);
    known(edge.to, `transitions.${edge.name}.to`);

    const key = `${edge.from} to ${edge.to}`;
    const other = seen.get(key);

    if (edge.from === edge.to || other !== undefined) {
      throw new TypeError(
        `${where}: ${key} is ${other === undefined ? "no move" : `both ${other} and ${edge.name}`}`,
      );
    }

    seen.set(key, edge.name);

    if (
      machine.event === "state-machine" &&
      Object.values(machine.transitions).some((each) => each.humanOnly === true)
    ) {
      throw new TypeError(`${where}: state-machine has no human-only moves`);
    }

    if (machine.final.includes(edge.from)) {
      throw new TypeError(
        `${where}: "${edge.from}" is final, but ${edge.name} leaves it`,
      );
    }
  }

  for (const [name, transition] of Object.entries(machine.transitions)) {
    for (const state of Object.keys(transition.flagged ?? {})) {
      if (!transition.from.includes(state)) {
        throw new TypeError(
          `${where}.transitions.${name}.flagged: "${state}" is not in from`,
        );
      }
    }
  }

  for (const state of machine.final) {
    known(state, "final");
  }
}

/** The machine on a logical table's column. */
function machineOn(
  machines: readonly BlockMachine[],
  table: string,
  column: string,
): BlockMachine {
  const found = machines.find(
    (each) => each.table === table && columnOf(each) === column,
  );

  if (found === undefined) {
    throw new TypeError(`no machine is declared on ${table}.${column}`);
  }

  return found;
}

/** The condition of the column's check: it holds one of the declared states. */
export function statesCheck(
  ctx: BlockSqlContext,
  machines: readonly BlockMachine[],
  table: string,
  column = "status",
): string {
  const states = machineStates(ctx, machines, table, column);

  return `${ctx.col(table, column)} in (${states.map(sqlString).join(", ")})`;
}

/**
 * The name of the move from `from` to `to` (two text expressions of states) as
 * SQL, or null for a pair the machine doesn't declare.
 */
export function transitionName(
  ctx: BlockSqlContext,
  machines: readonly BlockMachine[],
  table: string,
  from: string,
  to: string,
  column = "status",
): string {
  return nameOf(ctx, machineOn(machines, table, column), from, to);
}

function nameOf(
  ctx: BlockSqlContext,
  machine: BlockMachine,
  from: string,
  to: string,
): string {
  const arms = edgesOf(ctx, machine).map(
    (edge) =>
      `when ${sqlString(`${edge.from}>${edge.to}`)} then ${sqlString(edge.name)}`,
  );

  // In parentheses, because PL/pgSQL ends an `if` condition at a bare `then`.
  return `(\n      case ${from} || '>' || ${to}\n        ${arms.join("\n        ")}\n      end\n    )`;
}

/** The states only a human-only transition reaches and no record starts in. */
function decidedStates(
  machine: BlockMachine,
  edges: readonly Edge[],
): readonly string[] {
  return machine.states.filter((state) => {
    const reaching = edges.filter((edge) => edge.to === state);

    return (
      reaching.length > 0 &&
      !machine.initial.includes(state) &&
      reaching.every((edge) => edge.transition.humanOnly === true)
    );
  });
}

/**
 * The app's own `state-machine` machine on the column, by name. Its edges count
 * then, and it writes the history; the human-only moves still hold.
 */
function appMachine(
  ctx: BlockSqlContext,
  machine: BlockMachine,
): string | undefined {
  if (!ctx.installed("state-machine")) {
    return undefined;
  }

  const { schema, name } = ctx.tableName(machine.table);

  return appMachineName(
    ctx,
    `${schema}.${name}`,
    ctx.colName(machine.table, columnOf(machine)),
  );
}

/** Whether the app's own machine governs the column of a declared one. */
export function appGoverns(
  ctx: BlockSqlContext,
  machines: readonly BlockMachine[],
  table: string,
  column = "status",
): boolean {
  return appMachine(ctx, machineOn(machines, table, column)) !== undefined;
}

/** Whether this layout has the machine's column. */
function present(ctx: BlockSqlContext, machine: BlockMachine): boolean {
  return (
    ctx.mode !== "custom" &&
    (machine.needs === undefined ||
      (ctx.installed(machine.needs) &&
        ctx.of(machine.needs).mode !== "custom")) &&
    ctx.hasTable(machine.table) &&
    ctx.has(machine.table, columnOf(machine)) &&
    ctx.has(machine.table, "id")
  );
}

const list = (values: readonly string[]): string =>
  values.map(sqlString).join(", ");

/** Refuses `name` while a request for its approval waits for a decision. */
function pendingGate(
  ctx: BlockSqlContext,
  machine: BlockMachine,
  name: string,
  transition: MachineTransition,
): string {
  if (transition.approval === undefined || !ctx.installed("approvals")) {
    return "";
  }

  const approvals = ctx.of("approvals");

  if (approvals.mode === "custom") {
    return "";
  }

  const r = (column: string): string => approvals.col("requests", column);

  return `
  if v_move = ${sqlString(name)} and exists (
    select 1 from ${approvals.table("requests")} a
    where a.${r("subjectType")} = ${sqlString(ctx.naming.rename(machine.entity))}
      and a.${r("subjectId")} = new.${ctx.col(machine.table, "id")}::text
      and a.${r("action")} = ${sqlString(transition.approval)}
      and ${approvals.is("requests", "status", `a.${r("status")}`, ["pending"])}
  ) then
    ${fail("STATE_APPROVAL_REQUIRED", "that status change waits for its approval request", "42501")}
  end if;`;
}

function guardSql(
  ctx: BlockSqlContext,
  block: string,
  machine: BlockMachine,
): string {
  const column = columnOf(machine);
  const { table } = machine;
  const edges = edgesOf(ctx, machine);
  const owned = ctx.owns(table) && appMachine(ctx, machine) === undefined;
  const decided = decidedStates(machine, edges);

  const human = [
    ...new Set(
      edges
        .filter((edge) => edge.transition.humanOnly === true)
        .map((edge) => edge.name),
    ),
  ];

  if (!owned && human.length === 0) {
    return "";
  }

  const fn = ctx.fn(`guard_${machine.entity}_${column}`);
  const trigger = ctx.trigger(`${machine.entity}_${column}_guard`);
  const target = ctx.table(table);
  const col = ctx.col(table, column);

  const state = (row: string): string =>
    ctx.label(table, column, `${row}.${col}::text`);

  const tenant = ctx.has(table, "tenant")
    ? `new.${ctx.col(table, "tenant")}`
    : undefined;

  const humanGate =
    human.length === 0
      ? ""
      : `
  -- A person makes these moves, whichever function or statement asks.
  if v_move in (${list(human)})${decided.length === 0 ? "" : ` or (v_move is null and v_to in (${list(decided)}))`} then
    ${actorApprovalForbidden().replaceAll("\n", "\n  ")}
  end if;`;

  // A client role can't see every approval request, so where approvals decides
  // a move no client role makes it with an update.
  const permissions = Object.entries(
    Object.groupBy(Object.entries(machine.transitions), ([, transition]) =>
      transition.approval !== undefined && ctx.installed("approvals")
        ? ""
        : (transition.permission ?? ""),
    ),
  ).filter(([permission]) => permission !== "");

  const allowed =
    tenant === undefined
      ? "false"
      : `case ${permissions
          .map(
            ([permission, moves]) =>
              `when v_move in (${list((moves ?? []).map(([name]) => name))}) then ${ctx.can("tenant", tenant, ctx.permission(permission, operation(block, permission)))}`,
          )
          .join(" ")} else false end`;

  const clientGate = `
  if current_user::text in ('anon', 'authenticated') and not coalesce(${permissions.length === 0 ? "false" : allowed}, false) then
    ${fail("STATE_TRANSITION_FORBIDDEN", "the caller may not make that status change", "42501")}
  end if;`;

  const approvalGate = Object.entries(machine.transitions)
    .map(([name, transition]) => pendingGate(ctx, machine, name, transition))
    .join("");

  const edgeGate = owned
    ? `
  -- An import may set a status the machine has no move for.
  if ${ctx.importing()} then
    return null;
  end if;
  if v_move is null then
    ${raise(`the ${machine.entity.replaceAll("_", " ")} can't move from % to %`, "22023", "STATE_TRANSITION_INVALID", "v_from", "v_to")}
  end if;${clientGate}${approvalGate}`
    : "";

  const insertGate =
    decided.length === 0
      ? ""
      : `
drop trigger if exists ${ctx.trigger(`${machine.entity}_${column}_insert_guard`)} on ${target};
create trigger ${ctx.trigger(`${machine.entity}_${column}_insert_guard`)} after insert on ${target}
for each row when (new.${col}::text in (${decided
          .flatMap((each) => ctx.appValues(table, column, each))
          .map(sqlString)
          .join(", ")}))
execute function ${fn}();`;

  const inserted =
    decided.length === 0
      ? ""
      : `
  if tg_op = 'INSERT' then
    ${actorApprovalForbidden().replaceAll("\n", "\n  ")}
    return null;
  end if;`;

  return `
-- The ${machine.entity} ${column} moves only along its declared transitions (ADR 1434),
-- whichever function or statement changes it.
create or replace function ${fn}()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_from text;
  v_to text;
  v_move text;
begin${inserted}
  v_from := ${state("old")};
  v_to := ${state("new")};
  v_move := ${nameOf(ctx, machine, "v_from", "v_to")};${humanGate}${edgeGate}
  return null;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${target};
create trigger ${trigger} after update on ${target}
for each row when (old.${col} is distinct from new.${col})
execute function ${fn}();${insertGate}`;
}

/** The default key of one of the block's operations. */
function operation(block: string, action: string): string {
  const key = defaultOperationKey(block, action);

  if (key === undefined) {
    throw new TypeError(`${block} has no operation "${action}"`);
  }

  return key;
}

function recordSql(ctx: BlockSqlContext, machine: BlockMachine): string {
  if (!ctx.has(machine.table, "tenant")) {
    return "";
  }

  const column = columnOf(machine);
  const { table } = machine;
  const target = ctx.table(table);
  const col = ctx.col(table, column);
  const tenant = `new.${ctx.col(table, "tenant")}`;
  const id = `new.${ctx.col(table, "id")}::text`;
  const type = ctx.naming.rename(machine.entity);

  const state = (row: string): string =>
    ctx.label(table, column, `${row}.${col}::text`);

  const data = Object.entries(machine.data ?? {})
    .map(
      ([key, logical]) =>
        `,\n      ${sqlString(key)}, ${ctx.has(table, logical) ? `new.${ctx.col(table, logical)}` : "null"}`,
    )
    .join("");

  const app = appMachine(ctx, machine);

  // A machine of the app under another name records the change as its own.
  const event =
    machine.event === "block" || (app !== undefined && app !== type)
      ? ""
      : ctx.record({
          type: `${machine.entity}.status_changed`,
          payload: `jsonb_build_object(\n      'organizationId', ${tenant}::text,\n      'subjectType', ${sqlString(type)},\n      'subjectId', ${id},\n      'id', ${id},\n      'from', v_from,\n      'to', v_to,\n      'transition', ${nameOf(ctx, machine, "v_from", "v_to")},\n      'reason', ${REASON}${data}\n    )`,
          tenant,
          subject: `${sqlString(`${machine.subject}/`)} || ${id}`,
          audit: false,
        });

  const history =
    ctx.installed("state-machine") && app === undefined
      ? historyInsert(ctx.of("state-machine"), {
          name: type,
          tenant,
          id,
          from: "v_from",
          to: "v_to",
        })
      : "";

  const body = [event, history].filter(
    (part) => part !== "" && part !== "null;",
  );

  if (body.length === 0) {
    return "";
  }

  const fn = ctx.fn(`record_${machine.entity}_${column}`);
  const trigger = ctx.trigger(`${machine.entity}_${column}_record`);

  return `
-- Records each ${machine.entity} ${column} change. An import records none.
create or replace function ${fn}()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_from text := ${state("old")};
  v_to text := ${state("new")};
begin
  if ${ctx.importing()} then
    return null;
  end if;
  ${body.join("\n  ")}
  return null;
end;
$$;
${triggerGrant(`${fn}()`)}
drop trigger if exists ${trigger} on ${target};
create trigger ${trigger} after update on ${target}
for each row when (old.${col} is distinct from new.${col})
execute function ${fn}();`;
}

/** The guard and the record trigger of each machine a block declares. */
function machinesSql(
  ctx: BlockSqlContext,
  block: string,
  machines: readonly BlockMachine[],
): string {
  return machines
    .filter(
      (machine) => machine.event !== "state-machine" && present(ctx, machine),
    )
    .map(
      (machine) => `${guardSql(ctx, block, machine)}${recordSql(ctx, machine)}`,
    )
    .filter((part) => part !== "")
    .map((part) => `${part}\n`)
    .join("");
}

/**
 * The machines of `event: "state-machine"` as the contribution that block runs:
 * its trigger refuses, records and names the moves.
 */
export function contributedMachines(
  ctx: BlockSqlContext,
  machines: readonly BlockMachine[],
): readonly StateMachineContribution[] {
  return machines
    .filter((machine) => machine.event === "state-machine")
    .map((machine) => {
      const edges = edgesOf(ctx, machine);
      const { entry, name } = machineEntry(ctx, machine);

      return {
        name,
        entry: {
          ...entry,
          idType: "uuid",
          transitions: Object.fromEntries(
            Object.entries(Object.groupBy(edges, (edge) => edge.from)).map(
              ([from, moves]) => [from, (moves ?? []).map((move) => move.to)],
            ),
          ),
        },
        moves: Object.fromEntries(
          edges.map((edge) => [`${edge.from}>${edge.to}`, edge.name]),
        ),
      };
    });
}

function machineEntry(
  ctx: BlockSqlContext,
  machine: BlockMachine,
): StateMachineContribution {
  const { schema, name } = ctx.tableName(machine.table);

  return {
    name: ctx.naming.rename(machine.entity),
    entry: {
      table: `${schema}.${name}`,
      column: ctx.colName(machine.table, columnOf(machine)),
      id: ctx.colName(machine.table, "id"),
      tenant: ctx.colName(machine.table, "tenant"),
      initial: machine.initial[0] ?? "",
      transitions: {},
    },
  };
}

/** The module's own SQL with the triggers of its machines after it. */
export function bodyWithMachines(
  module: BlockSqlDefinition,
  ctx: BlockSqlContext,
  layout: BlockSqlLayout,
): string {
  return `${module.build(ctx, layout)}${machinesSql(ctx, module.name, module.machines ?? [])}`;
}

/** The declared machines as the `state-machine` block reads their history. */
export function declaredMachines(
  ctx: BlockSqlContext,
  machines: readonly BlockMachine[],
): readonly StateMachineContribution[] {
  return machines
    .filter(
      (machine) =>
        machine.event !== "state-machine" &&
        present(ctx, machine) &&
        ctx.has(machine.table, "tenant"),
    )
    .map((machine) => ({
      ...machineEntry(ctx, machine),
      declared: true,
      ...(machine.event === "block" ? { inFunctions: true } : {}),
    }));
}

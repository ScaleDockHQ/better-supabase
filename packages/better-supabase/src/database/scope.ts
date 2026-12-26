import type { OperationRunner } from "../core/runner.ts";
import type { IrBuilder } from "../ir/build.ts";
import type {
  Condition,
  MutationOp,
  Operation,
  OrderTerm,
  Selection,
  SelectOp,
} from "../ir/types.ts";
import type { TableMeta } from "../schema/types.ts";
import type { Scopes, ScopedTable } from "./compile.ts";
import type { Fields, QueryState, SelectState, Source } from "./expression.ts";

import { DbException } from "../core/errors.ts";
import { toDbError } from "../core/result.ts";
import { invalidRequest } from "../ir/build.ts";
import { and } from "../ir/types.ts";
import { encodeValue } from "../ir/wire.ts";
import { opaqueCondition } from "./compile.ts";
import { SqlExpression } from "./expression.ts";

/*
 * The plugins of a db rewrite repository operations. Every table a statement
 * names, in `from`, a join, a subquery or a `with`, is put to them here as a
 * read of that table, and what they add (the tenant, the rows not in the trash,
 * a masked view) becomes part of the statement.
 */

type Expression = SqlExpression<unknown>;

/** A table reference and the query it stands in. */
interface Reference {
  readonly source: Source;
  readonly state?: SelectState;
  /** The query the caller runs, not one inside it. */
  readonly outermost: boolean;
  readonly limit?: number | undefined;
  readonly ordered?: boolean;
}

function visitExpression(
  expression: Expression,
  visit: (expression: Expression) => void,
): void {
  visit(expression);
  const node = expression["~node"];

  if (node.kind === "text") {
    for (const item of node.args) {
      visitExpression(item, visit);
    }
  }
}

/** Every table reference in a query, each once. */
export class References {
  readonly found: Reference[] = [];
  readonly #states = new Set<QueryState>();

  addState(
    state: QueryState,
    outermost: boolean,
    outer: Pick<QueryState, "limit" | "orderBy"> = state,
  ): void {
    if (this.#states.has(state)) {
      return;
    }

    this.#states.add(state);

    if (state.failure) {
      throw new DbException(state.failure);
    }

    const limit = state.limit ?? outer.limit;
    const ordered = state.orderBy.length > 0 || outer.orderBy.length > 0;

    if (state.kind === "compound") {
      for (const side of [state.left, state.right]) {
        this.addState(side, outermost, {
          limit,
          orderBy: ordered ? [...state.orderBy, ...outer.orderBy] : [],
        });
      }
    } else {
      for (const [index, { source, on }] of state.sources.entries()) {
        if (source.query) {
          this.addState(source.query.state, false);
        } else {
          this.found.push(
            index === 0
              ? { source, state, outermost, limit, ordered }
              : { source, state, outermost: false },
          );
        }

        if (on) {
          this.addExpression(on);
        }
      }

      for (const item of [
        ...Object.values(state.fields ?? {}),
        ...state.where,
        ...state.groupBy,
        ...state.having,
      ]) {
        this.addExpression(item);
      }
    }

    for (const { by } of state.orderBy) {
      if (by instanceof SqlExpression) {
        this.addExpression(by);
      }
    }
  }

  addExpression(expression: Expression): void {
    visitExpression(expression, (item) => {
      const node = item["~node"];

      if (node.kind === "query") {
        this.addState(node.query, false);
      }
    });
  }
}

/**
 * The caller's condition for the plugins: `column op value` on the queried
 * table keeps its form, so a guard or a cache sees which rows it pins; anything
 * else is a condition they carry along.
 */
export function conditionOf(
  expression: Expression,
  source: Source,
  table: TableMeta,
): Condition {
  const node = expression["~node"];

  if (node.kind === "text" && node.all) {
    return {
      kind: "and",
      items: node.all.map((item) => conditionOf(item, source, table)),
    };
  }

  if (node.kind === "text" && node.test) {
    const { op, value } = node.test;
    const left = node.test.column["~node"];

    const column =
      left.kind === "column" &&
      left.source === source &&
      Object.hasOwn(table.columns, left.name)
        ? table.columns[left.name]
        : undefined;

    if (column && column.json !== true) {
      return {
        kind: "column",
        column: column.db,
        op,
        value: encodeValue(value),
      };
    }
  }

  return opaqueCondition(expression);
}

/** The columns of `source` that end up in the result, as the plugins see them. */
export function selectionOf(
  builder: IrBuilder,
  source: Source,
  table: TableMeta,
  fields: Fields | undefined,
  root: boolean,
): Selection {
  if (!fields) {
    return root
      ? builder.selection(table, undefined, undefined)
      : { columns: [], includes: [] };
  }

  const names = new Set<string>();

  const collect = (picked: Fields): void => {
    for (const field of Object.values(picked)) {
      visitExpression(field, (item) => {
        const node = item["~node"];

        if (node.kind === "column" && node.source === source) {
          names.add(node.name);
        } else if (node.kind === "query") {
          collectQuery(node.query);
        }
      });
    }
  };

  // A subquery in the result can return a column of the query around it.
  const collectQuery = (state: QueryState): void => {
    if (state.kind === "select") {
      collect(state.fields ?? {});
    } else {
      collectQuery(state.left);
      collectQuery(state.right);
    }
  };

  collect(fields);

  return {
    columns: [...names].map((name) => builder.selectColumn(table, name)),
    includes: [],
  };
}

function hasAggregate(state: SelectState): boolean {
  let found = state.groupBy.length > 0;

  const visit = (item: Expression): void => {
    const node = item["~node"];
    found ||= node.kind === "text" && node.aggregate === true;
  };

  for (const field of Object.values(state.fields ?? {})) {
    visitExpression(field, visit);
  }

  return found;
}

/** A plugin's throw, naming the plugin, as for a repository call. */
function hookError(name: string, hook: string, cause: unknown): DbException {
  return cause instanceof DbException
    ? cause
    : new DbException({
        ...toDbError(cause),
        details: `plugin "${name}" ${hook} threw`,
      });
}

function transformed(
  runner: OperationRunner,
  op: Operation,
  options: Readonly<Record<string, unknown>>,
  signal: AbortSignal | undefined,
): Operation {
  const hook = runner.hookArgs(op.table, options, signal);
  let current = op;

  for (const plugin of runner.runtime.plugins) {
    if (plugin.transformQuery) {
      try {
        current = plugin.transformQuery(current, hook);
      } catch (cause) {
        throw hookError(plugin.name, "transformQuery", cause);
      }
    }
  }

  return current;
}

/**
 * Refuses a rewrite the statement can't carry. Leaving it out would read more
 * than the plugin allows.
 */
function checkRewrite(before: SelectOp, after: Operation): SelectOp {
  const { key } = before.table;

  if (after.kind !== "select" || after.source !== undefined) {
    invalidRequest(
      `"${key}" is read through a function, which db.$sql can't do; read it with db.${key}`,
      key,
    );
  }

  const kept = new Set(after.selection.columns.map((column) => column.column));

  if (
    after.limit !== before.limit ||
    after.offset !== before.offset ||
    after.orderBy !== before.orderBy ||
    after.selection.includes.length > 0 ||
    before.selection.columns.some((column) => !kept.has(column.column))
  ) {
    invalidRequest(
      `a plugin changed which columns or how many rows of "${key}" are read, which db.$sql can't apply; read it with db.${key}`,
      key,
    );
  }

  return after;
}

/** Puts every table reference to the plugins. */
export function scopeReferences(
  runner: OperationRunner,
  references: References,
  streamed: boolean,
  signal: AbortSignal | undefined,
): Scopes {
  const { builder } = runner.runtime;
  const scopes = new Map<Source, ScopedTable>();

  for (const { source, state, outermost, limit, ordered } of references.found) {
    const table = builder.table(source.table ?? "");
    const root = state?.sources[0].source === source;

    const orderBy: readonly OrderTerm[] = ordered
      ? [{ column: "", direction: "asc" }]
      : [];

    const selection = selectionOf(builder, source, table, state?.fields, root);

    const { where, ...options } = source.options;

    // Paging rules are about what the caller gets back, so a table inside the
    // statement, and a stream, which reads in batches, count as no page.
    const page = outermost && root && !streamed;

    const op: SelectOp = {
      kind: "select",
      table,
      selection:
        page && hasAggregate(state)
          ? { ...selection, aggregate: { count: true, measures: [] } }
          : selection,
      where: and(
        builder.where(table, where),
        ...(root
          ? state.where.map((item) => conditionOf(item, source, table))
          : []),
      ),
      orderBy,
      limit: page ? limit : undefined,
      offset: page ? state.offset : undefined,
      count: undefined,
      head: !page,
      single: undefined,
    };

    const after = checkRewrite(op, transformed(runner, op, options, signal));

    scopes.set(source, { table: after.table, where: after.where });
  }

  return scopes;
}

/** A write after every plugin: scoped, stamped, validated, or a soft delete. */
export async function scopeMutation(
  runner: OperationRunner,
  op: MutationOp,
  options: Readonly<Record<string, unknown>>,
  signal: AbortSignal | undefined,
): Promise<MutationOp> {
  const after = transformed(runner, op, options, signal);

  if (after.kind === "select") {
    invalidRequest(`A plugin turned the ${op.kind} into a read`, op.table.key);
  }

  const hook = runner.hookArgs(op.table, options, signal);
  let current: MutationOp = after;

  for (const plugin of runner.runtime.plugins) {
    if (plugin.beforeMutation) {
      try {
        current = await plugin.beforeMutation(current, hook);
      } catch (cause) {
        throw hookError(plugin.name, "beforeMutation", cause);
      }
    }
  }

  return current;
}

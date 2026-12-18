import type { BlockSqlContext } from "./context.ts";

import { OPERATIONS } from "./modules/permissions-model.ts";
import { policy, renderPolicy } from "./policy.ts";

// Kept apart from template-rows-sql.ts: the orders client reaches that file
// through numbering-sql.ts, and these policies would pull the permission
// model and the policy renderer into its bundle.
/**
 * Restrictive policies on a table that holds template rows: a template row is
 * part of a template, so besides the table's own policies reading it needs
 * `templates.read` and writing it needs `templates.manage` in its tenant. Live
 * rows (`template` null) are left to the table's own policies. `table` and the
 * columns are the module's logical names. Empty for a table the app projects
 * through a view.
 */
export function templateRowPoliciesSql(
  ctx: BlockSqlContext,
  table: string,
  columns: { readonly tenant: string; readonly template: string },
): string {
  if (ctx.appViews.includes(table)) {
    return "";
  }

  const { schema, name } = ctx.tableName(table);

  return templateRowPolicies(ctx.of("templates"), {
    table: `${schema}.${name}`,
    target: ctx.table(table),
    name,
    tenant: ctx.col(table, columns.tenant),
    template: ctx.col(table, columns.template),
  });
}

/**
 * The policies of `templateRowPoliciesSql` for `table` (`schema.table`,
 * unquoted; `target` is it quoted), with the quoted tenant and template
 * columns. `templates` is the templates module's context, whose permission keys
 * they check.
 */
export function templateRowPolicies(
  templates: BlockSqlContext,
  args: {
    readonly table: string;
    readonly target: string;
    readonly name: string;
    readonly tenant: string;
    readonly template: string;
  },
): string {
  const read = templates.permission("read", OPERATIONS["templates.read"]);
  const manage = templates.permission("manage", OPERATIONS["templates.manage"]);
  const create = templates.permission("create", manage);
  const update = templates.permission("update", manage);
  const del = templates.permission("delete", manage);
  const live = `${args.template} is null`;
  const reads = `${live} or ${templates.scope.check(args.tenant, read)}`;
  const creates = `${live} or ${templates.scope.check(args.tenant, create)}`;
  const updates = `${live} or ${templates.scope.check(args.tenant, update)}`;
  const deletes = `${live} or ${templates.scope.check(args.tenant, del)}`;

  const make = (
    command: "select" | "insert" | "update" | "delete",
    suffix: string,
    using: string | null,
    check: string | null,
  ): string =>
    renderPolicy(
      policy({
        table: args.table,
        name: `${args.name}_template_${suffix}`,
        command,
        roles: ["authenticated"],
        permissive: false,
        using,
        check,
      }),
      { target: args.target },
    );

  return [
    make("select", "read", reads, null),
    make("insert", "insert", null, creates),
    make("update", "update", updates, updates),
    make("delete", "delete", deletes, null),
  ].join("\n");
}

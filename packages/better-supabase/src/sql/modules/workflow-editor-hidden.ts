import type { BlockSqlContext } from "../context.ts";

import { recordGuard } from "../record-guard.ts";
import { SERVICE_CALLER } from "../shared.ts";

/** The definitions table and the columns `definitionHidden` reads. */
export interface DefinitionHiddenTable {
  readonly definitions: string;
  readonly id: string;
  /** The scope column, when definitions may be system ones. */
  readonly scope: string | undefined;
  /** The read permission. */
  readonly read: string;
}

/**
 * PL/pgSQL that runs `missing`, the answer for a definition that doesn't exist,
 * unless the caller may read `definition` (a uuid expression) of `tenant`: the
 * read permission in its tenant, or, for a system definition, in any tenant, as
 * the definitions read policy decides.
 */
export function definitionHidden(
  ctx: BlockSqlContext,
  table: DefinitionHiddenTable,
): (definition: string, tenant: string, missing: string) => string {
  const { definitions, id, scope, read } = table;

  return (definition, tenant, missing) =>
    recordGuard({
      scope: ctx.scope,
      tenant,
      read: {
        test: (value) =>
          `(${value} is not null and ${ctx.can("tenant", value, read)})${
            scope === undefined
              ? ""
              : ` or (exists (select 1 from ${definitions} z where z.${id} = ${definition} and z.${scope} = 'system') and exists (select ${ctx.scope.ids(read)}))`
          }`,
      },
      missing,
      forbidden: missing,
      service: SERVICE_CALLER,
    });
}

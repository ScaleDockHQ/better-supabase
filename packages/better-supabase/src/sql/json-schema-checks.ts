import type { JsonSchemaCheck } from "./shared.ts";

import { sqlIdent, sqlString } from "../core/template.ts";
import { pgJsonschemaDocument } from "./pg-jsonschema.ts";
import { quotedTable, shortHash } from "./shared.ts";

// The check constraints live apart from shared.ts so runtime entries that
// share its helpers (the Workflow World, block manifests) do not load the
// draft-07 lowering. Only SQL generation imports this module.

/**
 * The constraint and trigger name of a check. A key that sanitizing or the
 * 63-byte limit would change (`notify.email`, `notify-email`, a long key) gets
 * a hash of the key, so two keys never share a name and drop each other's
 * check.
 */
function jsonCheckName(check: JsonSchemaCheck): string {
  const base = `bsb_json_${check.column}`;

  if (!check.where) {
    return base.slice(0, 63);
  }

  const key = check.where.value;
  const clean = key.replaceAll(/[^a-z0-9_]/gi, "_");
  const plain = `${base}_${clean}`;

  if (clean === key && plain.length <= 63) {
    return plain;
  }

  return `${plain.slice(0, 54)}_${shortHash(key)}`;
}

export function jsonSchemaChecks(checks: readonly JsonSchemaCheck[]): string {
  if (checks.length === 0) {
    return "";
  }

  const unchecked: string[] = [];

  const statements = checks.map((check) => {
    const target = quotedTable(check.table);
    const name = sqlIdent(jsonCheckName(check));
    const label = `${check.table}.${check.column}${check.where ? ` (${check.where.column} ${check.where.value})` : ""}`;
    const document = pgJsonschemaDocument(check.schema, label);

    for (const { format, path } of document.uncheckedFormats) {
      unchecked.push(
        `-- ${label}: format "${format}" at ${path} is not checked by the database.`,
      );
    }

    const schemaText = sqlString(JSON.stringify(document.schema));
    const matches = `extensions.jsonb_matches_schema(${schemaText}::json, ${sqlIdent(check.column)})`;

    const columns = check.where
      ? `${sqlIdent(check.column)}, ${sqlIdent(check.where.column)}`
      : sqlIdent(check.column);

    const args = [
      sqlString(check.column),
      schemaText,
      ...(check.where
        ? [sqlString(check.where.column), sqlString(check.where.value)]
        : []),
    ].join(", ");

    return [
      `alter table ${target} drop constraint if exists ${name};`,
      `alter table ${target} add constraint ${name}`,
      `  check (${check.where ? `${sqlIdent(check.where.column)} <> ${sqlString(check.where.value)} or ` : ""}${matches}) not valid;`,
      `alter table ${target} validate constraint ${name};`,
      `drop trigger if exists ${name} on ${target};`,
      `create trigger ${name} before insert or update of ${columns} on ${target}`,
      `  for each row execute function better_supabase.check_json_schema(${args});`,
    ].join("\n");
  });

  return `\n-- config.json schemas
-- Each check is added not valid and validated separately. On a large table,
-- move the validate statements to a later migration: adding a not valid check
-- blocks writes only briefly, and validating takes a lock that lets writes
-- continue. The trigger of the same name reports which part of the schema failed.
-- The schemas are draft-07 without format, the rules pg_jsonschema checks by.${
    unchecked.length === 0
      ? ""
      : `\n-- pg_jsonschema asserts no format on every version, so these need a pattern:\n${unchecked.join("\n")}`
  }
${statements.join("\n\n")}\n`;
}

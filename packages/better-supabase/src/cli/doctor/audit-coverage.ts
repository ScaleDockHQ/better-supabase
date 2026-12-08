import type { DoctorContext, FindingInput } from "./rules.ts";

import { tenantNameOf } from "../../config/index.ts";
import { auditExemptTag } from "../../sql/index.ts";
import { catalogOf, qualified, tableObject } from "./shared.ts";
import { taggedBlocks } from "./tagged-blocks.ts";

const escapeRegExp = (value: string): string =>
  value.replaceAll(/[.*+?^${}()|[\]\\]/g, "\\$&");

export interface Exemption {
  readonly glob: string;
  readonly reason: string | undefined;
  /** `{ class: "no-tenant-column" }`: every table without the tenant column. */
  readonly noTenantColumn?: true;
}

/**
 * `exempt` entries: a glob, `{ table, reason }` where `table` is a glob, or `{
 * class: "no-tenant-column", reason }` for the tables that have no tenant
 * column to audit by.
 */
export function exemptions(value: unknown): Exemption[] {
  const entries: unknown[] = Array.isArray(value) ? value : [];

  return entries.flatMap((entry): Exemption[] => {
    if (typeof entry === "string") {
      return [{ glob: entry, reason: undefined }];
    }

    if (typeof entry !== "object" || entry === null) {
      return [];
    }

    const reason =
      "reason" in entry && typeof entry.reason === "string"
        ? entry.reason.trim()
        : "";

    if ("class" in entry && entry.class === "no-tenant-column") {
      return [
        {
          glob: "class no-tenant-column",
          reason: reason === "" ? undefined : reason,
          noTenantColumn: true,
        },
      ];
    }

    if ("table" in entry && typeof entry.table === "string") {
      return [
        { glob: entry.table, reason: reason === "" ? undefined : reason },
      ];
    }

    return [];
  });
}

/** `exempt` globs (`public.*_archive`): `*` matches any run of characters. */
export const globs = (value: unknown): RegExp[] =>
  (Array.isArray(value) ? value : [])
    .filter((entry): entry is string => typeof entry === "string")
    .map(
      (glob) =>
        new RegExp(`^${glob.split("*").map(escapeRegExp).join(".*")}$`, "i"),
    );

/**
 * The module schemas and the app tables SQL modules adopted, which the audit
 * trigger skips.
 */
export function moduleOwned(context: DoctorContext): {
  schemas: ReadonlySet<string>;
  tables: ReadonlySet<string>;
} {
  const schemas = new Set<string>(["better_supabase"]);
  const tables = new Set<string>();

  for (const module of Object.values(taggedBlocks(context))) {
    if (module?.schema !== undefined) {
      schemas.add(module.schema);
    }

    for (const table of Object.values(module?.tables ?? {})) {
      if (table === null || table === undefined) {
        continue;
      }

      tables.add(
        table.includes(".")
          ? table
          : `${module?.schema ?? "better_supabase"}.${table}`,
      );
    }
  }

  return { schemas, tables };
}

/**
 * Tables in `config.schemas` without the `bsb_audit` trigger, when `audit` is
 * in `blocks`, and exemptions that give no reason.
 */
export function unauditedTables(context: DoctorContext): FindingInput[] {
  if (!context.config.blockNames.includes("audit")) {
    return [];
  }

  const entries = exemptions(
    context.config.blocks["audit"]?.options?.["exempt"],
  );

  const exempt = globs(
    entries.filter((entry) => !entry.noTenantColumn).map((entry) => entry.glob),
  );

  const tenantColumn =
    context.config.sql.tenantColumn ??
    `${tenantNameOf(context.config.blocks) ?? "organization"}_id`;

  const skipsUntenanted = entries.some((entry) => entry.noTenantColumn);
  const owned = moduleOwned(context);

  const unaudited = catalogOf(context)
    .tables.filter(
      (table) =>
        table.kind === "table" &&
        table.partitionOf === undefined &&
        context.config.schemas.includes(table.schema) &&
        !owned.schemas.has(table.schema) &&
        !owned.tables.has(qualified(table)) &&
        !exempt.some((pattern) => pattern.test(qualified(table))) &&
        auditExemptTag(table.comment ?? null) === undefined &&
        !(
          skipsUntenanted &&
          !table.columns.some((column) => column.name === tenantColumn)
        ) &&
        !table.triggers.some(
          (trigger) =>
            /^bsb?_audit/.test(trigger.name) ||
            trigger.function.split(".").at(-1) === "audit_row_change",
        ),
    )
    .map((table) => ({
      message: `${qualified(table)} has no audit trigger, so its inserts, updates and deletes are not in the audit log. Run \`select better_supabase.audit('${qualified(table)}')\` in a schema file, or list it in blocks.audit.options.exempt as \`{ table: '${qualified(table)}', reason: '...' }\`.`,
      target: qualified(table),
      object: tableObject(table),
    }));

  const unexplained = entries
    .filter((entry) => entry.reason === undefined)
    .map((entry) => ({
      message: entry.noTenantColumn
        ? "blocks.audit.options.exempt lists the no-tenant-column class without a reason. Write it as { class: 'no-tenant-column', reason: 'why tables without a tenant need no audit entry' }."
        : `blocks.audit.options.exempt lists ${entry.glob} without a reason. Write it as { table: '${entry.glob}', reason: 'why its changes need no audit entry' } so a reviewer can tell an intended gap from a forgotten table.`,
      target: `blocks.audit.options.exempt:${entry.glob}`,
    }));

  const taggedWithoutReason = catalogOf(context)
    .tables.filter(
      (table) =>
        context.config.schemas.includes(table.schema) &&
        auditExemptTag(table.comment ?? null)?.reason === undefined &&
        auditExemptTag(table.comment ?? null) !== undefined,
    )
    .map((table) => ({
      message: `${qualified(table)} is tagged @bsb audit-exempt without a reason. Write @bsb audit-exempt reason="why its changes need no audit entry" so a reviewer can tell an intended gap from a forgotten table.`,
      target: qualified(table),
      object: tableObject(table),
    }));

  return [...unaudited, ...unexplained, ...taggedWithoutReason];
}

/**
 * A table with a row audit trigger and statement audit triggers writes every
 * change twice.
 */
export function doubledAudit(context: DoctorContext): FindingInput[] {
  return catalogOf(context)
    .tables.filter(
      (table) =>
        table.kind === "table" &&
        table.partitionOf === undefined &&
        table.triggers.some(
          (trigger) =>
            trigger.name === "bsb_audit" ||
            trigger.name === "bs_audit" ||
            trigger.function.split(".").at(-1) === "audit_row_change",
        ) &&
        table.triggers.some(
          (trigger) =>
            trigger.name.startsWith("bsb_audit_stmt_") ||
            trigger.function.split(".").at(-1) === "audit_statement_change",
        ),
    )
    .map((table) => ({
      message: `${qualified(table)} has both a row audit trigger and statement audit triggers, so every change is written twice. Keep one: drop the bsb_audit trigger, or drop the bsb_audit_stmt_* triggers.`,
      target: qualified(table),
      object: tableObject(table),
    }));
}

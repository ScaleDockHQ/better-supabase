/**
 * Renders one SQL module's schema file with the options and neighbour blocks it
 * needs before every client function exists. The `api-schema` test and
 * `scripts/build-client-functions.ts` share it, so the generated
 * `CLIENT_FUNCTIONS` and the test read the same SQL.
 */
import type { BlockConfig } from "../../src/config/blocks.ts";

import { renderBlocks } from "../../src/sql/render.ts";

// list_roles and set_permission_override exist only under the catalog model,
// the approval policy functions only with tenant policies, and the document
// discount functions of promotions only once options.documents names a document type.
const MODULE_OPTIONS: ReadonlyMap<string, BlockConfig> = new Map([
  ["permissions", { model: "catalog" }],
  ["approvals", { options: { tenantPolicies: true } }],
  ["legal-entities", { options: { on: ["invoices"] } }],
  ["profiles", { options: { emailReadPermission: "members.read_emails" } }],
  ["promotions", { options: { documents: ["quote", "invoice"] } }],
]);

// Record access requests exist only next to a subject with a team, project
// costs only next to tasks, supplier statuses from qualifications only next
// to qualifications, drop ship purchase orders only next to inventory, and
// funding's time and invoice functions only next to those blocks, Intrastat
// only next to inventory, and the legal-entities number check only once
// options.on names a document kind.
const MODULE_BLOCKS: ReadonlyMap<string, readonly string[]> = new Map([
  ["access-requests", ["subjects"]],
  ["billable-time", ["tasks"]],
  ["contacts", ["qualifications"]],
  ["funding", ["time-entries", "invoices"]],
  ["orders", ["catalog", "inventory"]],
  ["shipments", ["inventory"]],
  ["legal-entities", ["invoices"]],
  ["promotions", ["quotes", "invoices"]],
]);

const TEAM_SUBJECT = {
  record: { table: "public.records", team: { actions: ["read"] } },
};

/** The schema file, with `billing` for a module that needs its customer column. */
export const schemaFileWith = (
  name: string,
  api: NonNullable<BlockConfig["api"]>,
): string => {
  try {
    const needs = MODULE_BLOCKS.get(name);

    const modules = { [name]: { ...MODULE_OPTIONS.get(name), api } };

    const files = needs
      ? renderBlocks([...needs, name], { modules, subjects: TEAM_SUBJECT })
      : renderBlocks([name], { modules });

    return files.find((file) => file.module === name && file.kind === "schema")!
      .contents;
  } catch {
    return renderBlocks(["billing", name], {
      modules: { [name]: { api } },
    }).find((file) => file.module === name && file.kind === "schema")!.contents;
  }
};

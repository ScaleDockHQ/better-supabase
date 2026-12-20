import type { BlockPermissionDeclaration } from "../block-permissions.ts";

import { defineBlockPermissions } from "../block-permissions.ts";

/**
 * Block-owned permission operations, scopes, default role grants and SQL
 * registration for `tasks`.
 */
export const TASKS_PERMISSIONS: BlockPermissionDeclaration<
  "tasks",
  {
    readonly read: { readonly key: "tasks.read"; readonly scope: "tenant" };
    readonly write: { readonly key: "tasks.write"; readonly scope: "tenant" };
    readonly manage: { readonly key: "tasks.manage"; readonly scope: "tenant" };
    readonly share: { readonly key: "tasks.share"; readonly scope: "tenant" };
  }
> = defineBlockPermissions({
  module: "tasks",
  sqlExport: "WORK_ITEMS",
  sqlImport: "./modules/tasks.ts",
  operations: {
    read: { key: "tasks.read", scope: "tenant" },
    write: { key: "tasks.write", scope: "tenant" },
    manage: { key: "tasks.manage", scope: "tenant" },
    share: { key: "tasks.share", scope: "tenant" },
  },
  defaultRoles: {
    admin: ["tasks.*"],
    member: ["tasks.read", "tasks.write", "tasks.share"],
  },
});

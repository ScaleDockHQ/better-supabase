import type { BlockSqlContext } from "../context.ts";
import type { OperationModule } from "./permissions-model.ts";

import { moduleOperations, modulePermissionKey } from "./permissions-model.ts";
import { MODULE_PERMISSION_SCOPES } from "./permissions-scopes.ts";

const isOperationModule = (name: string): name is OperationModule =>
  Object.hasOwn(MODULE_PERMISSION_SCOPES, name);

/**
 * The permission key per action of one block, after its
 * `blocks.<name>.permissions` renames. Empty for a block without operations or
 * in `custom` mode.
 */
export function ownOperationKeys(
  of: BlockSqlContext,
): Readonly<Record<string, string>> {
  const { module } = of;

  if (!isOperationModule(module) || of.mode === "custom") {
    return {};
  }

  return Object.fromEntries(
    Object.entries(moduleOperations(module)).map(([action, fallback]) => [
      action,
      modulePermissionKey(of, action, fallback),
    ]),
  );
}

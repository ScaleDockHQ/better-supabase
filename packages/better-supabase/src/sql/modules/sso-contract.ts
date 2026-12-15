import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";

import { SCIM_SYNC_LOG_CONTRACT } from "./sso-scim-sql.ts";

/** The functions of the sso module, with their argument and return types. */
export function contract(
  ctx: BlockSqlContext,
): readonly BlockSqlContractFunction[] {
  return [
    ...(ctx.flag("syncLog", false) ? SCIM_SYNC_LOG_CONTRACT : []),
    { name: "scim_group_role", args: ["{id}", "uuid"], returns: "text" },
    { name: "list_scim_group_roles", args: ["{id}"], returns: "jsonb" },
    {
      name: "update_scim_group_role",
      args: ["{id}", "uuid", "text"],
      returns: "jsonb",
    },
    { name: "scim_sync_member", args: ["uuid"], returns: "void" },
    {
      name: "deprovision_member",
      args: ["{id}", "uuid", "boolean"],
      returns: "boolean",
    },
    {
      name: "create_organization_domain",
      args: ["{id}", "text"],
      returns: "jsonb",
    },
    { name: "list_organization_domains", args: ["{id}"], returns: "jsonb" },
    { name: "organization_domain", args: ["uuid"], returns: "jsonb" },
    {
      name: "update_organization_domain",
      args: ["uuid", "text", "boolean"],
      returns: "jsonb",
    },
    { name: "delete_organization_domain", args: ["uuid"], returns: "boolean" },
    {
      name: "verify_organization_domain",
      args: ["uuid", "uuid"],
      returns: "jsonb",
    },
    {
      name: "check_sso_provider",
      args: ["{id}", "text[]", "uuid"],
      returns: "void",
    },
    {
      name: "register_sso_provider",
      args: ["{id}", "uuid", "text[]", "text", "uuid"],
      returns: "jsonb",
    },
    { name: "sso_provider", args: ["uuid", "uuid"], returns: "jsonb" },
    {
      name: "unregister_sso_provider",
      args: ["uuid", "uuid"],
      returns: "jsonb",
    },
    { name: "list_sso_providers", args: ["{id}"], returns: "jsonb" },
    {
      name: "page_organization_domains",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    { name: "page_sso_providers", args: ["{id}", "jsonb"], returns: "jsonb" },
    { name: "sso_domain_for", args: ["text"], returns: "jsonb" },
    { name: "sso_access_token_check", args: ["jsonb"], returns: "jsonb" },
    { name: "sso_on_auth_user", args: [], returns: "trigger" },
    { name: "scim_list_users", args: ["{id}"], returns: "jsonb" },
    { name: "scim_get_user", args: ["{id}", "uuid"], returns: "jsonb" },
    {
      name: "scim_save_user",
      args: ["{id}", "uuid", "jsonb", "integer"],
      returns: "jsonb",
    },
    { name: "scim_delete_user", args: ["{id}", "uuid"], returns: "boolean" },
    { name: "scim_list_groups", args: ["{id}"], returns: "jsonb" },
    { name: "scim_get_group", args: ["{id}", "uuid"], returns: "jsonb" },
    {
      name: "scim_save_group",
      args: ["{id}", "uuid", "jsonb", "integer"],
      returns: "jsonb",
    },
    { name: "scim_delete_group", args: ["{id}", "uuid"], returns: "boolean" },
  ];
}

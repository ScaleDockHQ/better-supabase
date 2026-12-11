import type { BlockSqlContractFunction } from "../context.ts";

export function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "rule_evaluate",
      args: ["jsonb", "jsonb", "jsonb", "text", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "rule_matches",
      args: ["jsonb", "jsonb", "jsonb", "text", "timestamptz"],
      returns: "boolean",
    },
    { name: "rule_token", args: ["text"], returns: "jsonb" },
    {
      name: "rule_from_evaluate",
      args: ["jsonb", "jsonb", "jsonb", "text", "timestamptz"],
      returns: "jsonb",
    },
    {
      name: "rule_due",
      args: ["jsonb", "jsonb", "jsonb", "text"],
      returns: "timestamptz",
    },
    {
      name: "rule_check",
      args: ["jsonb", "jsonb", "integer"],
      returns: "integer",
    },
    { name: "sync_rule_fields", args: ["text", "jsonb"], returns: "integer" },
    { name: "rule_fields_list", args: ["text"], returns: "jsonb" },
    { name: "rule_field_map", args: ["text"], returns: "jsonb" },
    { name: "upsert_rule", args: ["{id}", "jsonb"], returns: "jsonb" },
    {
      name: "rules_list",
      args: ["{id}", "text", "text", "boolean"],
      returns: "jsonb",
    },
    { name: "rule_get", args: ["uuid"], returns: "jsonb" },
    { name: "rule_versions_list", args: ["uuid"], returns: "jsonb" },
    { name: "set_rule_enabled", args: ["uuid", "boolean"], returns: "jsonb" },
    { name: "rank_rule", args: ["uuid", "text"], returns: "jsonb" },
    { name: "delete_rule", args: ["uuid"], returns: "boolean" },
    {
      name: "matching_rules",
      args: ["{id}", "text", "text", "jsonb", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "record_rule_evaluation",
      args: ["uuid", "text", "boolean", "jsonb", "text"],
      returns: "jsonb",
    },
    {
      name: "run_rules",
      args: ["{id}", "text", "text", "text", "jsonb", "text", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "run_timed_rule",
      args: ["uuid", "jsonb", "text", "timestamptz"],
      returns: "jsonb",
    },
    { name: "timed_rules", args: ["{id}"], returns: "jsonb" },
    {
      name: "preview_rule",
      args: ["{id}", "jsonb", "jsonb", "text", "timestamptz"],
      returns: "jsonb",
    },
    { name: "install_default_rules", args: ["{id}"], returns: "integer" },
    { name: "reset_default_rule", args: ["uuid"], returns: "jsonb" },
    {
      name: "rule_evaluations_list",
      args: ["uuid", "timestamptz", "bigint", "integer"],
      returns: "jsonb",
    },
  ];
}

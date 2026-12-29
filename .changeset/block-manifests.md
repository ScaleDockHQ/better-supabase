---
"better-supabase": minor
---

Each block now declares its tables and permission keys in its own SQL file, as `better_supabase.block_manifest_<block>()`. A block you install again under another name has one per instance. The functions every block shares, such as `data_lifecycle_tables`, `request_subject_export`, `data_lifecycle_credentials` and `operation_permission`, read those instead of holding one body built from every installed block. Adding a block no longer rewrites them, so two branches that each add a block usually merge without an extra migration. Run `better-supabase upgrade` and generate a migration once.

`contract.objects.json` groups `better_supabase` by block, so `contract diff` names the block that changed.

**Breaking:** `operation_permission` is now a `stable security definer` function and `data_lifecycle_credentials` reads the catalog. A function under `sharedFunctions` can't call either of them any more. Pass the permission key as a literal, or use a `permissionFilters` helper.

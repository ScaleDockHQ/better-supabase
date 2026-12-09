---
"better-supabase": patch
---

Inventory reorder settings clear in one call with `clearReorder` (`clear_level_reorder`, `clear_variant_reorder`), `setReorderSupplier` checks that a supplier of a `config.recordTypes` type exists in the level's organization, `clear_reorder_supplier` removes a deleted supplier from every setting, and `options.reorderChecks` refuses a reorder point without a quantity or maximum and a maximum under the point. The imports docs say how `process_import_dry_run` and pulls use an adopted chunk table.

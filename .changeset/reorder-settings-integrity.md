---
"better-supabase": minor
---

Inventory reorder settings clear in one call with `clearReorder` (`clear_level_reorder`, `clear_variant_reorder`), `clear_reorder_supplier(type, id, tenant?)` lets a security definer trigger of the app's remove a deleted supplier from every setting (service role only), and `options.reorderChecks` refuses a reorder point without a quantity or maximum and a maximum under the point. The imports docs say how `process_import_dry_run` and pulls use an adopted chunk table.

Behaviour change: `setReorderSupplier` (`set_reorder_supplier`) now refuses a supplier of a `config.recordTypes` type that doesn't exist in the level's organization, with `INVENTORY_SUPPLIER_NOT_FOUND`. A call that stored such a reference before now fails; references already stored stay as they are.

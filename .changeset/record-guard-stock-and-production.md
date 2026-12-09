---
"better-supabase": patch
---

Functions of the catalog, warehouse, manufacturing, assets, maintenance and LIMS blocks that take a record's id now answer a caller who can't read that record's organization exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the record but lacks the write permission still gets the block's forbidden hint.

A caller without read access now gets these answers, with SQLSTATE `P0002`, where they used to get the block's forbidden hint with SQLSTATE `42501`:

- `CATALOG_PRODUCT_NOT_FOUND`: `set_product_status`, `upsert_variant`, `upsert_product_option`, `reorder_product_options`, `set_product_options`, `set_product_categories`, `set_product_translation`, `create_product_media`, `reorder_product_media`. `CATALOG_VARIANT_NOT_FOUND`: `rank_variant`, `set_price`, `set_variant_translation`, `set_variant_trade_code`, `set_variant_discount_group`, `set_variant_status`. `CATALOG_CATEGORY_NOT_FOUND`: `move_category`. `CATALOG_COLLECTION_NOT_FOUND`: `add_to_collection`. `CATALOG_CHANNEL_NOT_FOUND`: `set_channel_listing`. `CATALOG_MEDIA_NOT_FOUND`: `update_product_media`. `CATALOG_SUPPLIER_ITEM_NOT_FOUND`: `promote_supplier_item`. The read test is `catalog.read`, as the catalog tables' select policies use.
- `WAREHOUSE_WAVE_NOT_FOUND`: `release_pick_wave`, `cancel_pick_wave`. `WAREHOUSE_PICK_LIST_NOT_FOUND`: `complete_pick_list`, `set_pick_route`. `WAREHOUSE_PICK_LINE_NOT_FOUND`: `record_pick`. `WAREHOUSE_COUNT_PLAN_NOT_FOUND`: `run_count_plan`. `WAREHOUSE_COUNT_NOT_FOUND`: `get_cycle_count_variance`, `post_cycle_count`. `WAREHOUSE_RECEIPT_NOT_FOUND`: `suggest_receipt_putaway`. The read test is `warehouse.read`; a pick list is also seen by the picker it is assigned to and by a holder of `warehouse.pick`, who can still pick from it, and a goods receipt by a holder of `warehouse.pick`, as before.
- `MANUFACTURING_BOM_NOT_FOUND`: `activate_bom`. `PRODUCTION_ORDER_NOT_FOUND`: `release_production_order`, `record_production_consumption`, `complete_production_order`, `cancel_production_order`. `PRODUCTION_OPERATION_NOT_FOUND`: `start_production_operation`, `finish_production_operation`. The read test is `manufacturing.read`.
- `ASSETS_LINK_TARGET_NOT_FOUND`: `set_asset_link`, for a caller without `assets.read` in the linked record's organization.

These now return as they do for a missing id, where they used to raise the block's forbidden hint:

- Return false: `purge_product`, `purge_variant`, `delete_product_option`, `delete_price_list`, `delete_price`, `delete_category`, `delete_collection`, `remove_from_collection`, `delete_catalog_channel`, `delete_product_media`, `delete_product_identifier`, `delete_product_relation`, `delete_supplier_item`, `delete_discount_group`, `delete_discount_rule` and `delete_putaway_rule`.
- Return null: `get_pick_wave`, `get_count_plan`, `get_putaway_rule`, `get_work_center`, `get_maintenance_meter` and `get_lims_method`.

No option or signature changes.

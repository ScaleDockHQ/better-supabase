---
"better-supabase": patch
---

Inventory functions that take a record's id now answer a caller who can't read that record's organization exactly as they answer for an id that doesn't exist, so no call tells a caller that an id exists in another organization. A caller who can read the organization's inventory but lacks the write permission still gets `INVENTORY_FORBIDDEN`.

A caller without read access to the other organization now gets these answers, with SQLSTATE `P0002`, where they used to get `INVENTORY_FORBIDDEN` with SQLSTATE `42501`:

- `INVENTORY_LOCATION_NOT_FOUND` ("location not found"): `set_location_active`, `set_location_address`, `adjust_stock`, `count_stock`, `reserve_stock`, `upsert_bin`, and `set_reorder_point`, `set_reorder_quantity`, `set_reorder_maximum` and `set_reorder_supplier` with a location.
- `INVENTORY_VARIANT_NOT_FOUND` ("variant not found"): `set_stock_item`, `upsert_lot`, `stock_valuation`, and the reorder setters without a location.
- `INVENTORY_ALLOCATION_NOT_FOUND`: `fulfill_allocation`, `restore_allocation`, `release_allocation`, `transfer_allocation`.
- `INVENTORY_COUNT_NOT_FOUND`: `record_count_line`, `post_stock_count`, `cancel_stock_count`.
- `INVENTORY_RESERVATION_NOT_FOUND`: `commit_reservation`.
- `INVENTORY_TRANSFER_NOT_FOUND`: `ship_transfer`, `receive_transfer`, `cancel_transfer`.
- `INVENTORY_PURCHASE_ORDER_NOT_FOUND`: `place_purchase_order`, `receive_purchase_order`, `cancel_purchase_order_quantity`, `cancel_purchase_order`.
- `INVENTORY_REQUISITION_NOT_FOUND`: `decide_purchase_requisition`, `get_purchase_requisition`, and `purchase_order_from_requisitions`, which used to answer `INVENTORY_REQUISITION_MIXED` or `INVENTORY_FORBIDDEN` for another organization's requisition.

`delete_location` and `release_reservation` now return `false` for such a caller, as they do for a missing id, instead of raising `INVENTORY_FORBIDDEN`. No option or signature changes.

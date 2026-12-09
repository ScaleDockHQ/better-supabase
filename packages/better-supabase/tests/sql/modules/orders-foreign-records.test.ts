import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("orders of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["catalog", "inventory", "orders"],
    // The rows go straight into the tables: the checks under test don't depend
    // on how an order was placed or fulfilled.
    setup: `  with row as (
    insert into better_supabase.orders (tenant_id, number, sequence, currency)
    values ('${OTHER}', 'O-1', 1, 'EUR')
    returning id
  )
  insert into public.foreign_ids select 'order', id from row;
  with row as (
    insert into better_supabase.order_fulfillments (tenant_id, order_id)
    select '${OTHER}', id from public.foreign_ids where kind = 'order'
    returning id
  )
  insert into public.foreign_ids select 'fulfillment', id from row;
  with row as (
    insert into better_supabase.order_returns (tenant_id, order_id)
    select '${OTHER}', id from public.foreign_ids where kind = 'order'
    returning id
  )
  insert into public.foreign_ids select 'return', id from row;
  with row as (
    insert into better_supabase.order_shipping_rates (tenant_id, name, currency)
    values ('${OTHER}', 'Post', 'EUR')
    returning id
  )
  insert into public.foreign_ids select 'rate', id from row;`,
    read: "orders.read",
    calls: {
      order: [
        "confirm_draft_order($id)",
        "hold_order($id)",
        "release_order_hold($id)",
        "set_order_variant($id, $id)",
        "select_order_variant($id)",
        "list_order_variants($id)",
        "create_fulfillment($id)",
        `request_return($id, '[]'::jsonb)`,
        "create_refund($id)",
      ],
      fulfillment: [
        "ship_fulfillment($id)",
        "deliver_fulfillment($id)",
        "cancel_fulfillment($id)",
      ],
      return: ["receive_return($id)", "reject_return($id)"],
      rate: ["delete_shipping_rate($id)"],
    },
    returns: new Set(["delete_shipping_rate"]),
    reads: new Set(["list_order_variants"]),
    forbidden: "42501 ORDERS_FORBIDDEN %",
  });
});

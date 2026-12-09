import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// The rows go straight into the tables: the checks under test don't depend on
// how a record was created.
const SETUP = [
  seed(
    "product",
    `insert into ${T}.products (tenant_id, slug, title) values ('${OTHER}', 'chair', 'Chair')`,
  ),
  seed(
    "variant",
    `insert into ${T}.product_variants (tenant_id, product_id, sku) values ('${OTHER}', $product, 'CH-1')`,
  ),
  seed(
    "location",
    `insert into ${T}.inventory_locations (tenant_id, code, name) values ('${OTHER}', 'MAIN', 'Main')`,
  ),
  seed(
    "bin",
    `insert into ${T}.stock_bins (tenant_id, location_id, code) values ('${OTHER}', $location, 'A-1')`,
  ),
  seed(
    "wave",
    `insert into ${T}.pick_waves (tenant_id, name, location_id) values ('${OTHER}', 'Morning', $location)`,
  ),
  seed(
    "list",
    `insert into ${T}.pick_lists (tenant_id, location_id, document_type, document_id) values ('${OTHER}', $location, 'order', 'O-1')`,
  ),
  seed(
    "allocation",
    `insert into ${T}.stock_allocations (tenant_id, variant_id, location_id, document_type, document_id, quantity) values ('${OTHER}', $variant, $location, 'order', 'O-1', 2)`,
  ),
  seed(
    "line",
    `insert into ${T}.pick_lines (tenant_id, pick_list_id, allocation_id, variant_id, quantity) values ('${OTHER}', $list, $allocation, $variant, 2)`,
  ),
  seed(
    "plan",
    `insert into ${T}.count_plans (tenant_id, name, location_id, every_days) values ('${OTHER}', 'Weekly', $location, 7)`,
  ),
  seed(
    "count",
    `insert into ${T}.stock_counts (tenant_id, location_id) values ('${OTHER}', $location)`,
  ),
  seed(
    "rule",
    `insert into ${T}.putaway_rules (tenant_id, location_id, bin_id) values ('${OTHER}', $location, $bin)`,
  ),
  seed(
    "purchase_order",
    `insert into ${T}.purchase_orders (tenant_id, location_id, currency) values ('${OTHER}', $location, 'EUR')`,
  ),
  seed(
    "receipt",
    `insert into ${T}.inventory_receipts (tenant_id, purchase_order_id, location_id) values ('${OTHER}', $purchase_order, $location)`,
  ),
].join("\n");

describe("warehouse records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["catalog", "inventory", "warehouse"],
    setup: SETUP,
    read: "warehouse.read",
    calls: {
      wave: [
        "release_pick_wave($id)",
        "cancel_pick_wave($id)",
        "get_pick_wave($id)",
      ],
      list: ["complete_pick_list($id)", "set_pick_route($id, array[$line])"],
      line: [`record_pick($id, '{"quantity": 1}'::jsonb)`],
      plan: ["run_count_plan($id)", "get_count_plan($id)"],
      count: ["get_cycle_count_variance($id)", "post_cycle_count($id)"],
      rule: ["delete_putaway_rule($id)", "get_putaway_rule($id)"],
      receipt: ["suggest_receipt_putaway($id)"],
    },
    returns: new Set([
      "get_pick_wave",
      "get_count_plan",
      "delete_putaway_rule",
      "get_putaway_rule",
    ]),
    reads: new Set([
      "get_pick_wave",
      "get_count_plan",
      "get_cycle_count_variance",
      "get_putaway_rule",
      "suggest_receipt_putaway",
    ]),
    forbidden: "42501 WAREHOUSE_FORBIDDEN %",
    holder: true,
  });
});

// A picker without warehouse.read sees the lists of their organization.
describe("pick lists of another organization, for a picker", BOOT, () => {
  foreignRecordTests({
    blocks: ["catalog", "inventory", "warehouse"],
    setup: SETUP,
    read: "warehouse.pick",
    calls: {
      list: ["complete_pick_list($id)", "set_pick_route($id, array[$line])"],
      line: [`record_pick($id, '{"quantity": 1}'::jsonb)`],
    },
    admits: new Set(["complete_pick_list", "set_pick_route", "record_pick"]),
    forbidden: "42501 WAREHOUSE_FORBIDDEN %",
  });
});

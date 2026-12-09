import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("manufacturing records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["catalog", "inventory", "manufacturing"],
    // The rows go straight into the tables: the checks under test don't depend
    // on how a record was created.
    setup: [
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
        "work_center",
        `insert into ${T}.work_centers (tenant_id, name) values ('${OTHER}', 'Saw')`,
      ),
      seed(
        "bom",
        `insert into ${T}.boms (tenant_id, variant_id, version) values ('${OTHER}', $variant, 1)`,
      ),
      seed(
        "order",
        `insert into ${T}.production_orders (tenant_id, number, sequence, variant_id, bom_id, quantity, location_id) values ('${OTHER}', 'MO-1', 1, $variant, $bom, 2, $location)`,
      ),
      seed(
        "operation",
        `insert into ${T}.production_order_operations (tenant_id, order_id, sequence, work_center_id, title) values ('${OTHER}', $order, 1, $work_center, 'Cut')`,
      ),
    ].join("\n"),
    read: "manufacturing.read",
    calls: {
      bom: ["activate_bom($id)"],
      work_center: ["get_work_center($id)"],
      order: [
        "release_production_order($id)",
        "record_production_consumption($id, $variant, 1)",
        "complete_production_order($id, 2)",
        "cancel_production_order($id)",
      ],
      operation: [
        "start_production_operation($id)",
        "finish_production_operation($id)",
      ],
    },
    returns: new Set(["get_work_center"]),
    reads: new Set(["get_work_center"]),
    forbidden: "42501 MANUFACTURING_FORBIDDEN %",
    holder: true,
  });
});

import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
  STORAGE,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("catalog records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["catalog", "attachments"],
    prelude: STORAGE,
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
        "other_variant",
        `insert into ${T}.product_variants (tenant_id, product_id, sku) values ('${OTHER}', $product, 'CH-2')`,
      ),
      seed(
        "option",
        `insert into ${T}.product_options (tenant_id, product_id, name) values ('${OTHER}', $product, 'Size')`,
      ),
      seed(
        "price_list",
        `insert into ${T}.catalog_price_lists (tenant_id, name) values ('${OTHER}', 'Trade')`,
      ),
      seed(
        "price",
        `insert into ${T}.product_prices (tenant_id, variant_id, currency, amount) values ('${OTHER}', $variant, 'EUR', 100)`,
      ),
      seed(
        "category",
        `insert into ${T}.catalog_categories (tenant_id, name, slug) values ('${OTHER}', 'Seats', 'seats')`,
      ),
      seed(
        "collection",
        `insert into ${T}.product_collections (tenant_id, title, slug) values ('${OTHER}', 'New', 'new')`,
      ),
      `  insert into ${T}.collection_products (tenant_id, collection_id, product_id)
  select '${OTHER}', c.id, p.id from public.foreign_ids c, public.foreign_ids p
  where c.kind = 'collection' and p.kind = 'product';`,
      seed(
        "channel",
        `insert into ${T}.catalog_channels (tenant_id, key, name) values ('${OTHER}', 'web', 'Web')`,
      ),
      seed(
        "attachment",
        `insert into ${T}.attachments (tenant_id, name, mime_type, size) values ('${OTHER}', 'chair.png', 'image/png', 1)`,
      ),
      seed(
        "media",
        `insert into ${T}.product_media (tenant_id, product_id, attachment_id, position) values ('${OTHER}', $product, $attachment, 0)`,
      ),
      seed(
        "identifier",
        `insert into ${T}.product_identifiers (tenant_id, variant_id, type, value) values ('${OTHER}', $variant, 'other', 'X-1')`,
      ),
      `  insert into ${T}.product_relations (tenant_id, from_variant_id, to_variant_id, kind)
  select '${OTHER}', f.id, t.id, 'alternative' from public.foreign_ids f, public.foreign_ids t
  where f.kind = 'variant' and t.kind = 'other_variant';`,
      seed(
        "supplier_item",
        `insert into ${T}.supplier_items (tenant_id, supplier_id, code) values ('${OTHER}', gen_random_uuid(), 'S-1')`,
      ),
      seed(
        "discount_group",
        `insert into ${T}.discount_groups (tenant_id, kind, code, name) values ('${OTHER}', 'product', 'A', 'Group A')`,
      ),
      seed(
        "discount_rule",
        `insert into ${T}.discount_rules (tenant_id) values ('${OTHER}')`,
      ),
    ].join("\n"),
    read: "catalog.read",
    calls: {
      product: [
        "set_product_status($id, 'active')",
        "upsert_variant($id, null, 'CH-3', null, null, null, null, null, null)",
        "upsert_product_option($id, null, 'Colour', array['Red'])",
        "reorder_product_options($id, array[$option])",
        `set_product_options($id, '[]'::jsonb)`,
        "set_product_categories($id, array[]::uuid[])",
        "set_product_translation($id, 'de', 'Stuhl', null)",
        "create_product_media($id, $attachment, null, null)",
        "reorder_product_media($id, array[$media])",
        "purge_product($id)",
      ],
      variant: [
        "rank_variant($id, 'b')",
        "set_price($id, 'EUR', '200', null, null, null, null)",
        "set_variant_translation($id, 'de', 'Stuhl')",
        "set_variant_trade_code($id, '1234')",
        "set_variant_discount_group($id, null)",
        "delete_product_relation($id, $other_variant, 'alternative')",
      ],
      other_variant: ["purge_variant($id)"],
      option: ["delete_product_option($id)"],
      price_list: ["delete_price_list($id)"],
      price: ["delete_price($id)"],
      category: ["move_category($id, null, 'b')", "delete_category($id)"],
      collection: [
        "add_to_collection($id, $product, null)",
        "remove_from_collection($id, $product)",
        "delete_collection($id)",
      ],
      channel: [
        "set_channel_listing($id, array[$product], true)",
        "delete_catalog_channel($id)",
      ],
      media: [
        `update_product_media($id, null, '{}'::jsonb)`,
        "delete_product_media($id)",
      ],
      identifier: ["delete_product_identifier($id)"],
      supplier_item: [
        "promote_supplier_item($id, 'S-1')",
        "delete_supplier_item($id)",
      ],
      discount_group: ["delete_discount_group($id)"],
      discount_rule: ["delete_discount_rule($id)"],
    },
    returns: new Set([
      "purge_product",
      "purge_variant",
      "delete_product_option",
      "delete_price_list",
      "delete_price",
      "delete_category",
      "remove_from_collection",
      "delete_collection",
      "delete_catalog_channel",
      "delete_product_media",
      "delete_product_identifier",
      "delete_product_relation",
      "delete_supplier_item",
      "delete_discount_group",
      "delete_discount_rule",
    ]),
    forbidden: "42501 CATALOG_FORBIDDEN %",
    holder: true,
  });
});

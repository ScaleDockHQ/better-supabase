import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("custom fields of another organization", BOOT, () => {
  foreignRecordTests({
    // field-encryption adds encrypt_field_definition; its pgcrypto calls go
    // through the extensions schema.
    blocks: ["field-encryption", "custom-fields"],
    prelude: "create schema if not exists extensions;",
    layout: {
      modules: {
        "custom-fields": {
          options: { valueWrite: { customer: "customers.update" } },
        },
      },
    },
    setup: [
      seed(
        "field",
        `insert into ${T}.field_definitions (tenant_id, entity, key, label, type) values ('${OTHER}', 'customer', 'tier', 'Tier', 'text')`,
      ),
      seed(
        "archived",
        `insert into ${T}.field_definitions (tenant_id, entity, key, label, type, archived_at) values ('${OTHER}', 'customer', 'old', 'Old', 'text', now())`,
      ),
      seed(
        "value",
        `insert into ${T}.field_values (tenant_id, subject_type, subject_id, definition_id, value_text) values ('${OTHER}', 'customer', 'c-1', $field, 'gold')`,
      ),
    ].join("\n"),
    read: "custom_fields.read",
    calls: {
      field: [
        "archive_field_definition($id)",
        "purge_field_definition($id)",
        "get_field_definition($id)",
        "rank_field_definition($id, 'V')",
        "encrypt_field_definition($id)",
      ],
      archived: ["restore_field_definition($id)"],
      value: ["update_field_value($id, 'silver')", "delete_field_value($id)"],
    },
    returns: new Set(["get_field_definition"]),
    reads: new Set(["get_field_definition"]),
    forbidden: "42501 CUSTOM_FIELD_FORBIDDEN %",
    holder: true,
  });
});

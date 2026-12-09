import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("legal entities of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["legal-entities"],
    setup: seed(
      "entity",
      `insert into ${T}.legal_entities (tenant_id, code, name) values ('${OTHER}', 'NL', 'Acme BV')`,
    ),
    read: "legal_entities.read",
    calls: {
      entity: [
        `update_legal_entity($id, '{"name":"Renamed"}'::jsonb)`,
        "set_default_legal_entity($id)",
        "set_legal_entity_archived($id, false)",
        `set_legal_entity_setting($id, 'invoice.footer', '{"value":"x"}'::jsonb)`,
        "reset_legal_entity_setting($id, 'invoice.footer')",
      ],
    },
    forbidden: "42501 LEGAL_ENTITY_FORBIDDEN %",
    holder: true,
  });
});

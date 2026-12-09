import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("risks of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["risks"],
    // create_risk runs as the service role and gives the risk its matrix.
    setup: `  insert into public.foreign_ids
  select 'risk', (better_supabase.create_risk('${OTHER}', '{"title": "Flood", "category": "safety"}'::jsonb) ->> 'id')::uuid;`,
    read: "risks.read",
    calls: {
      risk: [
        `update_risk($id, '{"title": "Flooding"}'::jsonb)`,
        "assess_risk($id, 2, 2, 1, 1)",
        "set_risk_treatment($id, 'mitigate')",
        "review_risk($id)",
        "archive_risk($id)",
        "restore_risk($id)",
        "close_risk($id, 'done')",
      ],
    },
    forbidden: "42501 RISK_FORBIDDEN %",
    holder: true,
  });
});

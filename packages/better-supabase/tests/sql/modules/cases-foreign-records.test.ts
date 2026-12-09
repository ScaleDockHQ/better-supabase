import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

const TASK = "00000000-0000-4000-8000-0000000000c1";

describe("cases records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["cases", "tasks"],
    declare: `  v_kind uuid;
  v_case uuid;`,
    setup: `  v_kind := (better_supabase.upsert_case_kind('${OTHER}', 'walk', 'Walkthrough', 'W') ->> 'id')::uuid;
  v_case := (better_supabase.open_case('${OTHER}', 'walk', 'Broken') ->> 'id')::uuid;
  insert into public.foreign_ids values
    ('kind', v_kind),
    ('case', v_case),
    ('action', (better_supabase.create_case_action(v_case, 'correction', 'Fix it') ->> 'actionId')::uuid);`,
    read: "cases.read",
    calls: {
      kind: ["archive_case_kind($id)", "restore_case_kind($id)"],
      case: [
        "update_case($id, '{}'::jsonb)",
        "record_case_root_cause($id, 'cause')",
        "record_case_effectiveness($id, true)",
        "create_case_action($id, 'correction', 'Fix it')",
        `link_case_action($id, '${TASK}'::uuid, 'correction')`,
        "case_close_blockers($id)",
        "close_case($id)",
        "cancel_case($id)",
        "reopen_case($id)",
        "get_case($id)",
      ],
      action: ["delete_case_action($id)"],
    },
    reads: new Set(["case_close_blockers", "get_case"]),
    forbidden: "42501 CASE_FORBIDDEN %",
  });
});

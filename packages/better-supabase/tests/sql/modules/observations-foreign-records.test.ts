import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("observation records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["observations"],
    declare: `  v_definition uuid;`,
    // The rows go straight into the tables: the checks under test don't depend on
    // how an observation was recorded.
    setup: `  insert into better_supabase.observation_definitions (tenant_id, key, title, value_type)
  values ('${OTHER}', 'grip', 'Grip strength', 'number')
  returning id into v_definition;
  insert into public.foreign_ids values ('definition', v_definition);
  insert into public.foreign_ids
  select 'observation', id from better_supabase.observation_insert('${OTHER}', v_definition, 'client', 'c-1', '12'::jsonb, now(), '{}'::jsonb, 'manual', null, null, null, null, '{}'::jsonb, 'final');`,
    read: "observations.read",
    calls: {
      definition: [
        "archive_observation_definition($id)",
        "restore_observation_definition($id)",
      ],
      observation: [
        "amend_observation($id, '{}'::jsonb, 'typo')",
        "mark_observation_error($id, 'typo')",
      ],
    },
    forbidden: "42501 OBSERVATION_FORBIDDEN %",
  });
});

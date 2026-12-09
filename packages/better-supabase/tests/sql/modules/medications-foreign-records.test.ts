import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

const SIGNATURE = "00000000-0000-4000-8000-0000000000c1";

describe("medication records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["medications", "signatures"],
    declare: `  v_medication uuid;
  v_order uuid;`,
    // The order and its dose go straight into the tables: the checks under test
    // don't depend on how they were prescribed or planned.
    setup: `  v_medication := (better_supabase.upsert_medication('${OTHER}', 'Paracetamol', 'mg') ->> 'id')::uuid;
  insert into better_supabase.medication_orders (tenant_id, subject_type, subject_id, medication_id, dose, dose_unit, as_needed, starts_on)
  values ('${OTHER}', 'client', 'c-1', v_medication, 1, 'mg', true, current_date)
  returning id into v_order;
  insert into public.foreign_ids values
    ('medication', v_medication),
    ('order', v_order);
  insert into better_supabase.medication_administrations (tenant_id, order_id, scheduled_at)
  values ('${OTHER}', v_order, now());
  insert into public.foreign_ids
  select 'administration', id from better_supabase.medication_administrations where order_id = v_order;`,
    read: "medications.read",
    calls: {
      medication: ["archive_medication($id)", "restore_medication($id)"],
      order: [
        "update_medication_order($id, '{}'::jsonb)",
        `approve_medication_order($id, '${SIGNATURE}'::uuid)`,
        "pause_medication_order($id)",
        "stop_medication_order($id, 'done')",
        "record_as_needed_administration($id)",
      ],
      administration: ["record_medication_administration($id, 'given')"],
    },
    forbidden: "42501 MEDICATION_FORBIDDEN %",
  });
});

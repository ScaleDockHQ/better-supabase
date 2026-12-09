import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
} from "../../fixtures/foreign-records.ts";

describe("care plan records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["care-plans", "versions", "signatures"],
    declare: `  v_plan uuid;
  v_problem uuid;
  v_goal uuid;`,
    setup: `  v_plan := (better_supabase.create_care_plan('${OTHER}', '{"subjectType": "client", "subjectId": "c-1", "title": "Plan"}') ->> 'id')::uuid;
  v_problem := (better_supabase.create_care_plan_problem(v_plan, '{"title": "Falls"}') ->> 'id')::uuid;
  v_goal := (better_supabase.create_care_plan_goal(v_problem, '{"title": "No falls"}') ->> 'id')::uuid;
  insert into public.foreign_ids values
    ('plan', v_plan),
    ('problem', v_problem),
    ('goal', v_goal),
    ('action', (better_supabase.create_care_plan_action(v_goal, '{"title": "Walk"}') ->> 'id')::uuid);`,
    read: "care_plans.read",
    calls: {
      plan: [
        "update_care_plan($id, '{}'::jsonb)",
        "create_care_plan_problem($id, '{}'::jsonb)",
        "publish_care_plan($id)",
        "archive_care_plan($id)",
        "restore_care_plan($id)",
        "request_care_plan_agreement($id, '{}'::uuid[])",
      ],
      problem: [
        "update_care_plan_problem($id, '{}'::jsonb)",
        "create_care_plan_goal($id, '{}'::jsonb)",
      ],
      goal: [
        "update_care_plan_goal($id, '{}'::jsonb)",
        "create_care_plan_action($id, '{}'::jsonb)",
        "record_care_plan_evaluation($id, 'met')",
      ],
      action: [
        "update_care_plan_action($id, '{}'::jsonb)",
        "start_care_plan_action($id)",
        "end_care_plan_action($id)",
        "review_care_plan_action($id)",
      ],
    },
    forbidden: "42501 CARE_PLAN_FORBIDDEN %",
  });
});

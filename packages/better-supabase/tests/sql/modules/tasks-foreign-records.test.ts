import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("tasks of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["tasks", "relations", "rank"],
    // The rows go straight into the tables: the checks under test don't depend
    // on how a task or project was created.
    setup: [
      seed(
        "project",
        `insert into ${T}.projects (tenant_id, key, name) values ('${OTHER}', 'OPS', 'Operations')`,
      ),
      seed(
        "task",
        `insert into ${T}.tasks (tenant_id, number, identifier, title) values ('${OTHER}', 1, 'TASK-1', 'Fix the gate')`,
      ),
      seed(
        "original",
        `insert into ${T}.tasks (tenant_id, number, identifier, title) values ('${OTHER}', 2, 'TASK-2', 'Fix the gate first')`,
      ),
    ].join("\n"),
    read: "tasks.read",
    calls: {
      task: [
        "clone_task($id)",
        "mark_duplicate($id, $original)",
        "set_task_needs($id, array[]::uuid[])",
        "claim_task($id)",
        "delegate_task($id, gen_random_uuid())",
        "hold_task($id, 'blocked')",
        "release_task_hold($id)",
        "close_task($id, 'completed')",
        "move_task($id)",
      ],
      project: [
        "clone_project($id)",
        `save_milestone('${OTHER}', null, jsonb_build_object('projectId', $id, 'name', 'Launch'))`,
      ],
    },
    forbidden: "42501 TASK_FORBIDDEN %",
    holder: true,
  });
});

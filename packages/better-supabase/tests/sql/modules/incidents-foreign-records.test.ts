import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

describe("incidents of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["tasks", "incidents"],
    // The rows go straight into the tables: the checks under test don't depend
    // on how a record was created.
    setup: [
      seed(
        "component",
        `insert into ${T}.incident_status_components (tenant_id, name) values ('${OTHER}', 'API')`,
      ),
      seed(
        "incident",
        `insert into ${T}.incidents (tenant_id, title) values ('${OTHER}', 'Outage')`,
      ),
      seed(
        "postmortem",
        `insert into ${T}.incident_postmortems (tenant_id, incident_id) values ('${OTHER}', $incident)`,
      ),
      seed(
        "task",
        `insert into ${T}.tasks (tenant_id, number, identifier, title) values ('${OTHER}', 1, 'T-1', 'Add an alert')`,
      ),
      seed(
        "action",
        `insert into ${T}.incident_postmortem_actions (tenant_id, postmortem_id, task_id) values ('${OTHER}', $postmortem, $task)`,
      ),
      seed(
        "filing",
        `insert into ${T}.incident_regulatory_filings (tenant_id, incident_id, regime, stage) values ('${OTHER}', $incident, 'nis2', 'early_warning')`,
      ),
    ].join("\n"),
    read: "incidents.read",
    calls: {
      component: ["delete_status_component($id)"],
      incident: [
        `update_incident($id, '{"title": "Partial outage"}'::jsonb)`,
        "post_incident_update($id, 'identified', 'Found it')",
        `set_incident_impacts($id, '[]'::jsonb)`,
        `upsert_incident_postmortem($id, '{"summary": "Disk"}'::jsonb)`,
        "publish_incident_postmortem($id)",
        `upsert_incident_regulatory_profile($id, '{"regimes": ["nis2"]}'::jsonb)`,
        "submit_incident_filing($id, 'nis2', 'early_warning')",
      ],
      postmortem: ["create_incident_postmortem_action($id, 'Add an alert')"],
      action: ["delete_incident_postmortem_action($id)"],
    },
    forbidden: "42501 INCIDENTS_FORBIDDEN %",
    holder: true,
  });
});

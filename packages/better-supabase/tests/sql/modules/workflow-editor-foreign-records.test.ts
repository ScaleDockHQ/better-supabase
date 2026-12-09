import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// The first organization, where the outsider holds every permission.
const HOME = "11111111-1111-4111-8111-111111111111";
const OUTSIDER = "00000000-0000-4000-8000-0000000000a1";

// The block creates pgcrypto in the extensions schema, which PGlite lacks.
const PRELUDE = "create schema if not exists extensions;";

const setup = [
  seed(
    "definition",
    `insert into ${T}.workflow_definitions (tenant_id, slug, name) values ('${OTHER}', 'onboard', 'Onboard')`,
  ),
  seed(
    "version",
    `insert into ${T}.workflow_versions (definition_id, version, graph) values ($definition, 1, '{"nodes": [], "edges": []}'::jsonb)`,
  ),
  seed(
    "trigger",
    `insert into ${T}.workflow_triggers (definition_id, kind) values ($definition, 'webhook')`,
  ),
].join("\n");

describe("workflow definitions of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["workflow-editor"],
    prelude: PRELUDE,
    setup,
    read: "workflow_editor.read",
    calls: {
      definition: [
        `upsert_workflow_draft($id, '{"nodes": [], "edges": []}'::jsonb)`,
        "workflow_start_target($id)",
        "start_test_run($id)",
        "set_workflow_definition_grant($id, 'user', 'someone', 'run')",
        "upsert_workflow_trigger($id, 'manual')",
        "upsert_workflow_alert($id, 'failed')",
      ],
      version: ["publish_workflow_version($id)"],
      trigger: ["rotate_workflow_webhook_token($id)"],
    },
    forbidden: "42501 WORKFLOW_FORBIDDEN %",
    holder: true,
  });
});

// A system definition has no organization, and every member with
// workflow_editor.read in any organization reads it, so the outsider gets a
// start target for their own organization rather than the missing answer.
// The edit calls are left out: for a system definition everyone but the
// service role gets WORKFLOW_FORBIDDEN, the outsider too.
const system = [
  // Reading a system definition goes through the caller's memberships
  // (tenant_ids_with), which the fixture's permission stub doesn't cover.
  `insert into auth.users (id) values ('${OUTSIDER}'), ('${READER}');`,
  `insert into ${T}.memberships (organization_id, user_id, role) values ('${HOME}', '${OUTSIDER}', 'owner'), ('${OTHER}', '${READER}', 'owner');`,
  seed(
    "system",
    `insert into ${T}.workflow_definitions (tenant_id, slug, name, scope) values (null, 'welcome', 'Welcome', 'system')`,
  ),
  seed(
    "published",
    `insert into ${T}.workflow_versions (definition_id, version, graph, status) values ($system, 1, '{"nodes": [], "edges": []}'::jsonb, 'published')`,
  ),
].join("\n");

describe("system workflow definitions", BOOT, () => {
  foreignRecordTests({
    blocks: ["workflow-editor"],
    prelude: PRELUDE,
    setup: system,
    read: "workflow_editor.read",
    calls: { system: [`workflow_start_target($id, '${HOME}')`] },
    shared: new Set(["system"]),
    forbidden: "42501 WORKFLOW_FORBIDDEN %",
    holder: true,
    // The holder holds nothing in the outsider's organization, so running there
    // is refused for them as for the reader.
    unheld: new Set(["workflow_start_target"]),
  });
});

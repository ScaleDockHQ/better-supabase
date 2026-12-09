import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// The block hashes bodies with pgcrypto, which it creates in `extensions`.
const PRELUDE = "create schema if not exists extensions;";

const template = seed(
  "template",
  `insert into ${T}.templates (tenant_id, type, name) values ('${OTHER}', 'note', 'Welcome')`,
);

describe("templates of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["templates"],
    prelude: PRELUDE,
    setup: template,
    read: "templates.read",
    calls: {
      template: [
        "delete_template($id)",
        "upsert_template_draft($id, '{}'::jsonb)",
        "publish_template_version($id)",
        "set_default_template($id, true)",
      ],
    },
    returns: new Set(["delete_template"]),
    forbidden: "42501 TEMPLATE_FORBIDDEN %",
    holder: true,
  });
});

const OUTSIDER = "00000000-0000-4000-8000-0000000000a1";
const HOME = "11111111-1111-4111-8111-111111111111";

// A system template is read through the caller's memberships
// (tenant_ids_with), so the outsider and the reader each own an organization.
// Every caller who reads templates somewhere sees it, and only the service
// role changes it: the outsider's answer differs from a missing id's, and the
// reader gets the forbidden hint.
describe("system templates", BOOT, () => {
  foreignRecordTests({
    blocks: ["templates"],
    prelude: PRELUDE,
    setup: [
      `  insert into auth.users (id) values ('${OUTSIDER}'), ('${READER}');`,
      `  insert into ${T}.memberships (organization_id, user_id, role) values ('${HOME}', '${OUTSIDER}', 'owner'), ('${OTHER}', '${READER}', 'owner');`,
      seed(
        "system",
        `insert into ${T}.templates (tenant_id, scope, type, name) values (null, 'system', 'note', 'Starter')`,
      ),
    ].join("\n"),
    read: "templates.read",
    shared: new Set(["system"]),
    calls: {
      system: [
        "delete_template($id)",
        "upsert_template_draft($id, '{}'::jsonb)",
        "publish_template_version($id)",
        "set_default_template($id, true)",
      ],
    },
    returns: new Set(["delete_template"]),
    forbidden: "42501 TEMPLATE_FORBIDDEN %",
  });
});

// PGlite has no pgmq, which the queue block under reminders uses at run time;
// its data file only lists the queues.
const QUEUE = `create schema if not exists pgmq;
create function pgmq.list_queues() returns table (queue_name text) language sql as $$ select null::text where false $$;`;

// Workflows a template starts need workflow-editor, and schedules need
// reminders, which keeps their rules.
describe(
  "template workflows and schedules of another organization",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["reminders", "workflow-editor", "templates"],
      prelude: `${PRELUDE}\n${QUEUE}`,
      setup: [
        template,
        seed(
          "definition",
          `insert into ${T}.workflow_definitions (tenant_id, slug, name) values ('${OTHER}', 'welcome', 'Welcome')`,
        ),
        // The holder detaches the workflow attached here.
        `  insert into ${T}.template_workflows (template_id, definition_id)
    select t.id, d.id from public.foreign_ids t, public.foreign_ids d
    where t.kind = 'template' and d.kind = 'definition';`,
        seed(
          "schedule",
          `insert into ${T}.template_schedules (template_id, tenant_id) values ($template, '${OTHER}')`,
        ),
      ].join("\n"),
      read: "templates.read",
      calls: {
        template: [
          "attach_template_workflow($id, $definition, '{}'::jsonb, true)",
          "detach_template_workflow($id, $definition)",
        ],
        schedule: ["delete_template_schedule($id)"],
      },
      returns: new Set([
        "detach_template_workflow",
        "delete_template_schedule",
      ]),
      forbidden: "42501 TEMPLATE_FORBIDDEN %",
      holder: true,
    });
  },
);

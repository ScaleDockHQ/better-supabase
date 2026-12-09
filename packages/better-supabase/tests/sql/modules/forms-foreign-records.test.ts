import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// The rows go straight into the tables: the checks under test don't depend on
// how a form was published or answered. The reader answered the submission.
const PRELUDE = `create schema if not exists extensions;
create function extensions.jsonschema_validation_errors(schema json, instance json)
returns text[] language sql immutable as $$ select '{}'::text[] $$;`;

const SETUP = [
  seed(
    "form",
    `insert into ${T}.forms (tenant_id, key, title) values ('${OTHER}', 'feedback', 'Feedback')`,
  ),
  seed(
    "version",
    `insert into ${T}.form_versions (tenant_id, form_id, number, definition, schema) values ('${OTHER}', $form, 1, '{}'::jsonb, '{}'::jsonb)`,
  ),
  seed(
    "submission",
    `insert into ${T}.form_submissions (tenant_id, form_id, version_id, respondent_id) values ('${OTHER}', $form, $version, '${READER}')`,
  ),
].join("\n");

describe("forms of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["forms"],
    prelude: PRELUDE,
    setup: SETUP,
    read: "forms.read",
    calls: {
      form: [
        "update_form($id, 'Survey')",
        `publish_form_version($id, '{}'::jsonb)`,
        "get_form($id)",
        `submit_form($id, '{}'::jsonb)`,
        "form_nps($id)",
      ],
      version: ["get_form_version($id)"],
    },
    reads: new Set(["get_form", "get_form_version"]),
    forbidden: "42501 FORM_FORBIDDEN %",
    holder: true,
  });
});

// A submitter sees the forms of their organization, and a respondent their own
// submission, as the submissions' select policy decides; neither reviews it.
describe("form submissions of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["forms"],
    prelude: PRELUDE,
    setup: SETUP,
    read: "forms.submit",
    calls: {
      form: [`submit_form($id, '{}'::jsonb)`],
      submission: [
        "review_form_submission($id, 'accepted')",
        "archive_form_submission($id)",
        "restore_form_submission($id)",
        "purge_form_submission($id)",
      ],
    },
    admits: new Set(["submit_form"]),
    forbidden: "42501 FORM_FORBIDDEN %",
    holder: true,
  });
});

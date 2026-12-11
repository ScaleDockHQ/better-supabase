import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const SOMEONE = "00000000-0000-4000-8000-0000000000d1";

// The rows go straight into the tables: the checks under test don't depend on
// how content was reported. `person` authors the item, is banned, sent the
// notice and filed the appeal.
const setup = (person: string): string =>
  [
    `  insert into auth.users (id) values ('${person}');`,
    seed(
      "item",
      `insert into ${T}.moderation_items (tenant_id, subject_type, subject_id, author_id) values ('${OTHER}', 'note', 'n1', '${person}')`,
    ),
    seed(
      "ban",
      `insert into ${T}.moderation_bans (tenant_id, user_id) values ('${OTHER}', '${person}')`,
    ),
    seed(
      "notice",
      `insert into ${T}.moderation_notices (tenant_id, subject_type, subject_id, explanation, notifier_id, good_faith, item_id) values ('${OTHER}', 'note', 'n1', 'Unlawful', '${person}', true, $item)`,
    ),
    seed(
      "appeal",
      `insert into ${T}.moderation_appeals (tenant_id, notice_id, appellant_id, reasons) values ('${OTHER}', $notice, '${person}', 'Wrong call')`,
    ),
  ].join("\n");

const BAN_CALLS = ["unban_user($id)"];
const NOTICE_CALLS = ["decide_notice($id, 'reject', null)"];
const APPEAL_CALLS = ["decide_appeal($id, 'upheld', 'Checked again')"];

describe("moderation records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["moderation"],
    setup: setup(SOMEONE),
    read: "moderation.read",
    calls: {
      item: [
        "moderate($id, 'approve', null)",
        "issue_statement($id, 'removal', 'The facts', null, 'Terms 4.1', false, false, null)",
        "list_statements($id)",
      ],
      ban: BAN_CALLS,
      notice: NOTICE_CALLS,
      appeal: APPEAL_CALLS,
    },
    admits: new Set(["list_statements"]),
    forbidden: "42501 MODERATION_FORBIDDEN %",
    holder: true,
  });
});

// Without the read key a member still sees their own ban, notice and appeal,
// and the statements on their own content, as the select policies and
// list_statements say; deciding on them still needs the manage or ban key.
describe(
  "moderation records of another organization, for the person they concern",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["moderation"],
      setup: setup(READER),
      read: "moderation.report",
      calls: {
        item: ["list_statements($id)"],
        ban: BAN_CALLS,
        notice: NOTICE_CALLS,
        appeal: APPEAL_CALLS,
      },
      admits: new Set(["list_statements"]),
      forbidden: "42501 MODERATION_FORBIDDEN %",
    });
  },
);

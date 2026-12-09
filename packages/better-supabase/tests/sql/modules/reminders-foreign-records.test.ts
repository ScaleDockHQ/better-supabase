import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  seed,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";
const OUTSIDER = "00000000-0000-4000-8000-0000000000a1";

// PGlite has no pgmq, which the queue block that reminders requires uses. Its
// schema calls pgmq only at run time and its data file lists the queues, so an
// empty list_queues lets it install.
const PRELUDE = `create schema if not exists pgmq;
create function pgmq.list_queues() returns table (queue_name text) language sql as $$ select null::text where false $$;`;

const reminder = (user: string): string =>
  seed(
    "reminder",
    `insert into ${T}.reminders (tenant_id, subject_type, subject_id, user_id) values ('${OTHER}', 'task', 'one', '${user}')`,
  );

// Reminders have no read policy: a caller sees their own reminder only while
// they may manage reminders in its organization, so the outsider's own
// reminder in an organization they can't manage answers as missing.
describe("a reminder in another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["reminders"],
    prelude: PRELUDE,
    setup: reminder(OUTSIDER),
    read: "reminders.manage",
    calls: { reminder: ["delete_reminder($id)"] },
    returns: new Set(["delete_reminder"]),
    reads: new Set(["delete_reminder"]),
    forbidden: "42501 REMINDER_FORBIDDEN %",
  });
});

describe("a reminder in another organization, for its owner", BOOT, () => {
  foreignRecordTests({
    blocks: ["reminders"],
    prelude: PRELUDE,
    setup: reminder(READER),
    read: "reminders.manage",
    calls: { reminder: ["delete_reminder($id)"] },
    returns: new Set(["delete_reminder"]),
    admits: new Set(["delete_reminder"]),
    forbidden: "42501 REMINDER_FORBIDDEN %",
  });
});

import { describe } from "vitest";

import {
  BOOT,
  foreignRecordTests,
  OTHER,
  READER,
  STORAGE,
} from "../../fixtures/foreign-records.ts";

const T = "better_supabase";

// The rows go straight into the tables: the checks under test don't depend on
// how a conversation was opened. `contact` is the user the conversation's
// contact signs in as.
const setup = (
  contact: string | null,
): string => `  v_inbox := gen_random_uuid();
  insert into ${T}.inboxes (id, tenant_id, name) values (v_inbox, '${OTHER}', 'Support');
  insert into public.foreign_ids values ('inbox', v_inbox);
  v_person := gen_random_uuid();
  insert into ${T}.people (id, tenant_id, name, lifecycle, user_id) values (v_person, '${OTHER}', 'Ada', 'customer', ${contact === null ? "null" : `'${contact}'`});
  insert into public.foreign_ids values ('contact', v_person);
  v_conv := gen_random_uuid();
  insert into ${T}.conversations (id, tenant_id, kind, access) values (v_conv, '${OTHER}', 'inbox', 'tenant');
  insert into ${T}.inbox_conversations (id, tenant_id, inbox_id, contact_id) values (v_conv, '${OTHER}', v_inbox, v_person);
  insert into public.foreign_ids values ('conversation', v_conv);
  v_message := gen_random_uuid();
  insert into ${T}.messages (id, tenant_id, conversation_id, body) values (v_message, '${OTHER}', v_conv, 'Hello');
  insert into ${T}.inbox_message_details (message_id, tenant_id, conversation_id, direction, author_type) values (v_message, '${OTHER}', v_conv, 'inbound', 'contact');
  insert into public.foreign_ids values ('message', v_message);
  insert into ${T}.inbox_message_templates (tenant_id, name, channel, body) values ('${OTHER}', 'welcome', 'email', 'Hi') returning id into v_template;
  insert into public.foreign_ids values ('template', v_template);`;

const DECLARE = `v_inbox uuid;
  v_person uuid;
  v_conv uuid;
  v_message uuid;
  v_template uuid;`;

const CONVERSATION = [
  `send_inbox_message($id, '{"message": "Hi"}'::jsonb)`,
  "set_conversation_status($id, 'resolved')",
  "set_bot_mode($id, 'bot')",
  "set_active_stream($id, 'stream-1')",
  `schedule_inbox_message($id, '{"body": "Later"}'::jsonb, now() + interval '1 day')`,
  `upsert_inbox_draft($id, '{"body": "Draft"}'::jsonb)`,
];

describe("inbox records of another organization", BOOT, () => {
  foreignRecordTests({
    blocks: ["messaging", "contacts", "attachments", "reactions", "inbox"],
    prelude: `${STORAGE}
set check_function_bodies = off;`,
    declare: DECLARE,
    setup: setup(null),
    read: "inbox.read",
    calls: {
      inbox: [
        `update_inbox($id, '{"name": "Help"}'::jsonb)`,
        `set_inbox_member($id, '${READER}')`,
      ],
      conversation: CONVERSATION,
      message: [
        "edit_inbox_message($id, 'Edited')",
        "react_to_inbox_message($id, 'heart')",
      ],
      template: ["delete_message_template($id)"],
      contact: ["purge_contact($id)"],
    },
    returns: new Set(["delete_message_template"]),
    forbidden: "42501 INBOX_FORBIDDEN %",
    holder: true,
    // Only a message's author edits it; the holder didn't write this one.
    unheld: new Set(["edit_inbox_message"]),
  });
});

// The conversation's contact reads it without the read key, as the select
// policy decides: they write in it, and get the forbidden hint on staff calls.
describe(
  "inbox conversations of another organization, for their contact",
  BOOT,
  () => {
    foreignRecordTests({
      blocks: ["messaging", "contacts", "attachments", "inbox"],
      prelude: `${STORAGE}
set check_function_bodies = off;`,
      declare: DECLARE,
      setup: setup(READER),
      read: "none.read",
      calls: { conversation: CONVERSATION },
      admits: new Set(["send_inbox_message"]),
      forbidden: "42501 INBOX_FORBIDDEN %",
    });
  },
);

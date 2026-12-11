import type { BlockSqlContext, BlockSqlContractFunction } from "../context.ts";
import type { BlockSqlDefinition, BlockSqlLayout } from "../module-types.ts";

import { CONVERSATION_TO_TASK } from "../../blocks/inbox/automations.ts";
import { columnCheck, localeCheck, localeStep } from "../codes.ts";
import { schemaPreamble } from "../shared.ts";
import { shippedAutomation } from "./automation-defaults.ts";
import { inboxDraftFunctions, inboxDraftsDdl } from "./inbox-drafts.ts";
import { inboxFunctions } from "./inbox-functions.ts";
import { INBOX_NAMES, inboxSql } from "./inbox-names.ts";
import { inboxScheduleFunctions } from "./inbox-schedule.ts";
import { inboxSeeds } from "./inbox-seeds.ts";
import { inboxServiceFunctions } from "./inbox-service.ts";
import {
  inboxHelpers,
  inboxRealtime,
  inboxStorage,
  inboxTables,
} from "./inbox-tables.ts";

const TEMPLATE_LANGUAGE_CHECK = "bsb_inbox_message_templates_language";

function build(ctx: BlockSqlContext, layout: BlockSqlLayout): string {
  if (ctx.mode === "custom") {
    return "";
  }

  const q = inboxSql(ctx, layout.accessProvider?.operations);
  const teams = ctx.installed("teams") ? ctx.of("teams") : undefined;
  const sharedTeams = teams !== undefined;

  return `${schemaPreamble(ctx)}
-- A shared inbox on the messaging core: each conversation with a contact is
-- a core conversation of kind inbox, each message (or internal note) a core
-- message with its inbox fields in inbox_message_details, and files are
-- attachments. Across the in-app widget and the channels
-- better-supabase/chat-sdk connects, with assignment to members and teams,
-- bot hand-off and delivery status. Staff read through the inbox.read key; a
-- signed-in contact reads their own conversations without the notes. Writes
-- go through the functions.
${inboxTables(q, sharedTeams)}${columnCheck(ctx, "templates", "language", TEMPLATE_LANGUAGE_CHECK, localeCheck)}

${inboxDraftsDdl(q)}

${inboxHelpers(q)}

${inboxFunctions(
  q,
  teams && {
    create: teams.fn("create_team"),
    add: teams.fn("create_team_member"),
    remove: teams.fn("delete_team_member"),
  },
)}

${inboxServiceFunctions(q)}

${inboxScheduleFunctions(q)}

${inboxDraftFunctions(q)}

${inboxRealtime(q)}

${inboxStorage(q)}`;
}

function contract(): readonly BlockSqlContractFunction[] {
  return [
    {
      name: "create_inbox",
      args: ["{id}", "text", "text", "jsonb", "text", "text"],
      returns: "jsonb",
    },
    { name: "update_inbox", args: ["uuid", "jsonb"], returns: "jsonb" },
    {
      name: "set_inbox_member",
      args: ["uuid", "uuid", "text"],
      returns: "boolean",
    },
    { name: "create_inbox_team", args: ["{id}", "text"], returns: "jsonb" },
    {
      name: "set_inbox_team_member",
      args: ["uuid", "uuid", "boolean"],
      returns: "boolean",
    },
    { name: "start_conversation", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "send_inbox_message", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "record_inbound", args: ["jsonb"], returns: "jsonb" },
    {
      name: "assign_conversation",
      args: ["uuid", "uuid", "uuid"],
      returns: "jsonb",
    },
    {
      name: "set_conversation_status",
      args: ["uuid", "text", "timestamptz"],
      returns: "jsonb",
    },
    { name: "set_bot_mode", args: ["uuid", "text", "text"], returns: "jsonb" },
    { name: "set_active_stream", args: ["uuid", "text"], returns: "jsonb" },
    { name: "mark_conversation_read", args: ["uuid"], returns: "timestamptz" },
    {
      name: "react_to_inbox_message",
      args: ["uuid", "text", "boolean", "text"],
      returns: "jsonb",
    },
    {
      name: "create_inbox_attachment",
      args: ["uuid", "text", "text", "bigint"],
      returns: "jsonb",
    },
    {
      name: "edit_inbox_message",
      args: ["uuid", "text", "boolean"],
      returns: "jsonb",
    },
    {
      name: "list_inbox_conversations",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    { name: "get_conversation", args: ["uuid"], returns: "jsonb" },
    {
      name: "list_inbox_messages",
      args: ["uuid", "timestamptz", "uuid", "integer", "timestamptz", "uuid"],
      returns: "jsonb",
    },
    { name: "list_conversation_events", args: ["uuid"], returns: "jsonb" },
    { name: "inbox_counts", args: ["{id}"], returns: "jsonb" },
    {
      name: "record_delivery",
      args: ["uuid", "text", "text", "text", "text"],
      returns: "jsonb",
    },
    {
      name: "set_delivery_status",
      args: ["text", "text", "text", "text"],
      returns: "integer",
    },
    {
      name: "store_inbound_event",
      args: ["text", "text", "text", "jsonb", "uuid", "{id}"],
      returns: "jsonb",
    },
    {
      name: "set_inbound_event_status",
      args: ["uuid", "text", "text", "interval", "interval"],
      returns: "boolean",
    },
    {
      name: "pending_inbound_events",
      args: ["integer", "integer"],
      returns: "jsonb",
    },
    {
      name: "purge_inbound_events",
      args: ["interval", "integer"],
      returns: "integer",
    },
    { name: "wake_snoozed_conversations", args: [], returns: "integer" },
    {
      name: "schedule_inbox_message",
      args: ["uuid", "jsonb", "timestamptz"],
      returns: "jsonb",
    },
    { name: "list_scheduled_inbox_messages", args: ["uuid"], returns: "jsonb" },
    {
      name: "reschedule_inbox_message",
      args: ["uuid", "timestamptz"],
      returns: "jsonb",
    },
    { name: "cancel_inbox_message", args: ["uuid"], returns: "boolean" },
    {
      name: "publish_due_inbox_messages",
      args: ["integer"],
      returns: "integer",
    },
    {
      name: "upsert_inbox_draft",
      args: ["uuid", "jsonb", "jsonb"],
      returns: "jsonb",
    },
    {
      name: "suggest_inbox_draft",
      args: ["uuid", "jsonb", "jsonb"],
      returns: "jsonb",
    },
    { name: "list_inbox_drafts", args: ["uuid"], returns: "jsonb" },
    { name: "send_inbox_draft", args: ["uuid", "jsonb"], returns: "jsonb" },
    { name: "discard_inbox_draft", args: ["uuid"], returns: "boolean" },
    {
      name: "upsert_message_template",
      args: ["{id}", "jsonb"],
      returns: "jsonb",
    },
    { name: "delete_message_template", args: ["uuid"], returns: "boolean" },
    { name: "purge_contact", args: ["uuid"], returns: "jsonb" },
    { name: "get_inbox_message", args: ["uuid"], returns: "jsonb" },
    { name: "pending_inbox_files", args: ["integer"], returns: "jsonb" },
    { name: "inbox_file_failed", args: ["uuid", "text"], returns: "boolean" },
  ];
}

export const INBOX: BlockSqlDefinition = {
  internal: [
    "inbox_contact_ids",
    "inbox_conversation_allowed",
    "inbox_note_readable",
    "inbox_can_conversation",
    "inbox_conversation_json",
    "inbox_messages_json",
    "inbox_contact_read_at",
    "inbox_contact_json",
    "inbox_contacts_json",
    "inbox_add_message",
    "inbox_file_allowed",
    "inbox_message_broadcast",
    "inbox_conversation_broadcast",
    "inbox_delivery_broadcast",
  ],
  name: "inbox",
  scopes: ["tenant"],
  title: "Shared inbox",
  description:
    "Conversations with contacts across the in-app widget and chat channels, on the messaging core: inboxes, members and teams, contacts who are people of the contacts block, messages and internal notes with scanned files, mentions, assignment, bot hand-off, read state, delivery status, stored webhook events, message templates, scheduled replies and reply drafts, including ai drafts staff review. Staff read with inbox.read; contacts read their own conversations without the notes; Realtime pings carry ids only.",
  requires: [
    "memberships",
    "permissions",
    "updated-at",
    "teams",
    "messaging",
    "attachments",
    "contacts",
  ],
  integrates: [
    "queue",
    "notifications",
    "reactions",
    "data-lifecycle",
    "automations",
    "tasks",
    "tags",
  ],
  providerFunctions: ["idsWithFor"],
  target: "schema",
  modes: ["managed", "custom"],
  version: 12,
  upgrades: [
    {
      from: 11,
      description:
        "Checks that a message template's language is a BCP 47 tag, not valid for stored rows",
      sql: (ctx) =>
        localeStep(
          ctx,
          "templates",
          "language",
          TEMPLATE_LANGUAGE_CHECK,
          false,
        ),
    },
  ],
  names: INBOX_NAMES,
  contract,
  build,
  data: (ctx) =>
    shippedAutomation(ctx, CONVERSATION_TO_TASK, {
      module: "tasks",
      entity: "task",
    }),
  topics: (ctx) => {
    const { topic } = inboxSql(ctx);

    return [`${topic}:org:{organizationId}`];
  },
  seeds: inboxSeeds,
};

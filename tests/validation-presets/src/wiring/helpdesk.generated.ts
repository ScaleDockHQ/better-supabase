import {
  type RpcClient,
  defineBlocks,
  rpcTransport,
} from "better-supabase/blocks";
import { saasBlock } from "better-supabase/blocks/saas";
import { supportBlock } from "better-supabase/blocks/support";
import { permissionsBlock } from "better-supabase/blocks/permissions";
import { apiKeysBlock } from "better-supabase/blocks/api-keys";
import { attachmentsBlock } from "better-supabase/blocks/attachments";
import { auditBlock } from "better-supabase/blocks/audit";
import { billingBlock } from "better-supabase/blocks/billing";
import { commentsBlock } from "better-supabase/blocks/comments";
import { enrollmentsBlock } from "better-supabase/blocks/enrollments";
import { documentLinksBlock } from "better-supabase/blocks/document-links";
import { entitlementsBlock } from "better-supabase/blocks/entitlements";
import { inboxBlock } from "better-supabase/blocks/inbox";
import { queueBlock } from "better-supabase/blocks/queue";
import { knowledgeBlock } from "better-supabase/blocks/knowledge";
import { messagingBlock } from "better-supabase/blocks/messaging";
import { timelineBlock } from "better-supabase/blocks/timeline";
import { notificationsBlock } from "better-supabase/blocks/notifications";
import { onboardingBlock } from "better-supabase/blocks/onboarding";
import { organizationsBlock } from "better-supabase/blocks/organizations";
import { outboxBlock } from "better-supabase/blocks/outbox";
import { contactsBlock } from "better-supabase/blocks/contacts";
import { pipelinesBlock } from "better-supabase/blocks/pipelines";
import { profilesBlock } from "better-supabase/blocks/profiles";
import { relationsBlock } from "better-supabase/blocks/relations";
import { automationsBlock } from "better-supabase/blocks/automations";
import { savedViewsBlock } from "better-supabase/blocks/saved-views";
import { searchBlock } from "better-supabase/blocks/search";
import { settingsBlock } from "better-supabase/blocks/settings";
import { slaBlock } from "better-supabase/blocks/sla";
import { subjectsBlock } from "better-supabase/blocks/subjects";
import { tagsBlock } from "better-supabase/blocks/tags";
import { teamsBlock } from "better-supabase/blocks/teams";
import { tasksBlock } from "better-supabase/blocks/tasks";

import { blockConfig } from "./helpdesk.blocks.generated.ts";

/** The installed blocks, with the settings `better-supabase gen` writes from the config. */
export const blockSet = defineBlocks(blockConfig, {
  saas: saasBlock,
  support: supportBlock,
  permissions: permissionsBlock,
  apiKeys: apiKeysBlock,
  attachments: attachmentsBlock,
  audit: auditBlock,
  billing: billingBlock,
  comments: commentsBlock,
  enrollments: enrollmentsBlock,
  documentLinks: documentLinksBlock,
  entitlements: entitlementsBlock,
  inbox: inboxBlock,
  queue: queueBlock,
  knowledge: knowledgeBlock,
  messaging: messagingBlock,
  timeline: timelineBlock,
  notifications: notificationsBlock,
  onboarding: onboardingBlock,
  organizations: organizationsBlock,
  outbox: outboxBlock,
  contacts: contactsBlock,
  pipelines: pipelinesBlock,
  profiles: profilesBlock,
  relations: relationsBlock,
  automations: automationsBlock,
  savedViews: savedViewsBlock,
  search: searchBlock,
  settings: settingsBlock,
  sla: slaBlock,
  subjects: subjectsBlock,
  tags: tagsBlock,
  teams: teamsBlock,
  tasks: tasksBlock,
});

/**
 * The blocks as typed clients, acting as the caller of `supabase`: its
 * token, so RLS and each function's checks apply.
 */
export function blocks(supabase: RpcClient) {
  return blockSet.create({ transport: rpcTransport(supabase) });
}
